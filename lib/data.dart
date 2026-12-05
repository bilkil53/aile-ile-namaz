import 'dart:async';
import 'package:flutter/foundation.dart' show ValueNotifier;
import 'package:intl/intl.dart' show DateFormat;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'all_prayed.dart';
import 'cuma_reminder.dart';
import 'data_export.dart';
import 'lang.dart';
import 'local_store.dart';
import 'log.dart';
import 'notifications.dart';
import 'settings.dart';
import 'sync_logic.dart';
import 'models.dart';
import 'privacy.dart';
import 'pro.dart';
import 'push.dart';

SupabaseClient get supa => Supabase.instance.client;

/// Giriş yapılmadıysa (misafir) 'local'.
String get myId => supa.auth.currentUser?.id ?? 'local';

bool get isGuest => supa.auth.currentUser == null;

String todayStr() => DateFormat('yyyy-MM-dd').format(DateTime.now());

/// Tüm sunucu işlemleri burada. Yetki kontrolü veritabanında (RLS + fonksiyonlar)
/// yapılır; istemci sadece çağırır.
class Repo {
  // ---- Havuzlar ----
  static Future<List<Pool>> myPools() async {
    final rows = await supa
        .from('pools')
        .select('id, name, owner_id, invite_code')
        .order('created_at');
    return rows.map<Pool>((r) => Pool.fromMap(r)).toList();
  }

  /// Bireysel mod (Aile ekranındaki "Bireysel Mod"): havuzu yok ya da havuzunda tek kişi.
  static Future<bool> isSolo() async {
    final pools = await myPools();
    return pools.isEmpty || (await members(pools.first.id)).length <= 1;
  }

  /// Geçersiz kodda false döner. Başarılıysa yöneticiye istek gitmiş olur.
  static Future<bool> requestJoin(String code, String role, String icon) async {
    final res = await supa.rpc('request_join', params: {
      'p_code': code,
      'p_role_title': role,
      'p_icon': icon,
    });
    return res != null;
  }

  static Future<void> leavePool(String poolId) {
    invalidatePools();
    return supa.rpc('leave_pool', params: {'p_pool': poolId});
  }

  // ---- Üyeler ve yönetim ----
  static Future<List<Member>> members(String poolId) async {
    final rows = await supa
        .from('pool_members')
        .select('user_id, role_title, icon, gender, profiles(display_name)')
        .eq('pool_id', poolId)
        .order('joined_at');
    final list = rows.map<Member>((r) => Member.fromMap(r)).toList();
    rememberNames(rows.map((r) => (r['profiles'] as Map?)?['display_name'] as String?)); // hata raporunda silinsin
    return list;
  }

  static Future<List<JoinRequest>> pendingRequests(String poolId) async {
    final rows = await supa
        .from('join_requests')
        .select('id, user_id, role_title, icon, created_at, profiles(display_name)')
        .eq('pool_id', poolId)
        .eq('status', 'pending')
        .gte('created_at', DateTime.now().toUtc().subtract(const Duration(minutes: 5)).toIso8601String())
        .order('created_at');
    rememberNames(rows.map((r) => (r['profiles'] as Map?)?['display_name'] as String?)); // hata raporunda silinsin
    return rows.map<JoinRequest>((r) => JoinRequest.fromMap(r)).toList();
  }

  /// Reis onaylarken iki tarafın rolünü birden belirler.
  static Future<void> approveWithRoles(String requestId,
      {required String memberRole,
      required String memberIcon,
      String? ownerRole,
      String? ownerIcon,
      String? memberGender,
      String? ownerGender}) =>
      supa.rpc('approve_join_with_roles', params: {
        'p_request': requestId,
        'p_member_role': memberRole,
        'p_member_icon': memberIcon,
        'p_owner_role': ownerRole,
        'p_owner_icon': ownerIcon,
        'p_member_gender': memberGender,
        'p_owner_gender': ownerGender,
      });

  /// Kendi havuzum yoksa otomatik oluşturur (davet kodu hazır gelir).
  static Future<void> ensureMyPool() async {
    invalidatePools();
    await supa.rpc('ensure_my_pool');
  }

  static Future<void> cancelRequest(String requestId) =>
      supa.rpc('cancel_join_request', params: {'p_request': requestId});

  /// Gönderdiğim bekleyen istekler: (id, havuz adı, reis adı, gönderim zamanı). 5 dk geçerli.
  static Future<List<(String, String, String, DateTime)>> myOutgoingRequests() async {
    final rows = await supa.rpc('my_outgoing_requests') as List<dynamic>;
    return [
      for (final r in rows.cast<Map<String, dynamic>>())
        (
          r['id'] as String,
          r['pool_name'] as String? ?? '',
          r['owner_name'] as String? ?? '',
          DateTime.tryParse(r['created_at'] as String? ?? '')?.toLocal() ?? DateTime.now(),
        ),
    ];
  }

  static Future<void> setMemberRole(String poolId, String userId, String role, String icon, {String? gender}) =>
      supa.rpc('set_member_role',
          params: {'p_pool': poolId, 'p_user': userId, 'p_role': role, 'p_icon': icon, 'p_gender': gender});

  /// Reis havuzu tamamen kapatır (üyelik ve olaylar silinir).
  static Future<void> deletePool(String poolId) async {
    invalidatePools();
    await supa.from('pools').delete().eq('id', poolId);
  }

  /// Havuzdaki kendi üyeliğim (ünvan + simge); yoksa null.
  static Future<Member?> myMember() async {
    if (isGuest) return null;
    try {
      final pools = await myPools().timeout(const Duration(seconds: 6));
      if (pools.isEmpty) return null;
      return (await members(pools.first.id).timeout(const Duration(seconds: 6)))
          .where((m) => m.userId == myId)
          .firstOrNull;
    } catch (_) {
      return null;
    }
  }

  /// Bu kullanıcı "Muaf" işaretleyebilir mi? (erkek ünvan/simgede hayır)
  static Future<bool> canExcuse() async {
    if (isGuest) return true;
    try {
      final pools = await myPools().timeout(const Duration(seconds: 6));
      if (pools.isEmpty) return AppSettings.prefs.getString('cuma.myGender') == 'f'; // bireysel: kendi beyanı
      final ms = await members(pools.first.id).timeout(const Duration(seconds: 6));
      if (ms.length <= 1) return AppSettings.prefs.getString('cuma.myGender') == 'f'; // bireysel mod: kendi beyanı
      final me = ms.where((m) => m.userId == myId).firstOrNull;
      return me == null || canBeExcused(me.roleTitle, me.icon, me.gender);
    } catch (_) {
      // Çevrimdışı: reisin belirlediği son bilinen cinsiyet (Cuma uyarısı için saklanır).
      // Bilinmiyorsa izin verme: kontrol tamamlanana kadar "Muaf" gizli kalır.
      return AppSettings.prefs.getString('cuma.myGender') == 'f';
    }
  }

  /// Kullanıcı adı (tüm sekmelerde aynı görünür), önbellekli.
  static String? _myName;
  static Future<String> myDisplayName() async {
    if (_myName != null) return _myName!;
    if (isGuest) return t('Misafir', 'Guest');
    try {
      final p = await supa
          .from('profiles')
          .select('display_name')
          .eq('id', myId)
          .maybeSingle()
          .timeout(const Duration(seconds: 6));
      final n = (p?['display_name'] as String? ?? '').trim();
      _myName = n.isNotEmpty ? n : (supa.auth.currentUser?.email ?? '').split('@').first;
      // Görünen ad yoksa e-postadan türetilen ad hatırlanmaz ("info", "test" gibi sözcükleri silmesin)
      rememberNames([n, supa.auth.currentUser?.userMetadata?['full_name'] as String?]);
      await AppSettings.prefs.setString('myName', _myName!);
      return _myName!;
    } catch (_) {
      // Çevrimdışı: son bilinen ad
      final cached = AppSettings.prefs.getString('myName') ?? '';
      if (!cached.contains('@')) rememberNames([cached]);
      return cached;
    }
  }

  static Future<void> reject(String requestId) =>
      supa.rpc('reject_join', params: {'p_request': requestId});

  static Future<void> removeMember(String poolId, String userId) =>
      supa.rpc('remove_member', params: {'p_pool': poolId, 'p_user': userId});

  static Future<void> transferOwnership(String poolId, String newOwnerId) =>
      supa.rpc('transfer_ownership',
          params: {'p_pool': poolId, 'p_new_owner': newOwnerId});

  static Future<String> regenerateCode(String poolId) async {
    final res =
        await supa.rpc('regenerate_invite_code', params: {'p_pool': poolId});
    return res as String;
  }

  // ---- Namaz durumları ----
  /// Kendi kaydım: sunucudan (olmazsa telefondaki son bilinen + bekleyenler). Gezintide boş.
  /// Başkasının Muaf'ı boş döner: yalnız kişinin kendisi görür (aile verisi family_day_prayers işlevinden,
  /// sunucu da gizler; işlev henüz yoksa doğrudan okunur ve burada gizlenir).
  static Future<Map<String, Map<String, PrayerStatus>>> dayPrayers(
      List<String> userIds, String date) async {
    if (userIds.isEmpty) return {};
    if (isGuest) return {myId: LocalStore.day(date)};
    try {
      final rows = await _dayRows(userIds, date).timeout(const Duration(seconds: 8));
      final out = <String, Map<String, PrayerStatus>>{};
      for (final r in rows) {
        final uid = r['user_id'] as String;
        if (!userIds.contains(uid)) continue;
        final m = {for (final k in prayerKeys) k: PrayerStatusX.parse(r[k] as String?)};
        out[uid] = uid == myId ? m : hideExcused(m);
      }
      // Bekleyen (gönderilmemiş) kendi işaretlerimi üstüne koy
      final mine = {...?out[myId], ..._pendingFor(date)};
      if (userIds.contains(myId)) {
        out[myId] = mine;
        await LocalStore.saveDay(date, mine);
      }
      return out;
    } catch (_) {
      if (userIds.contains(myId)) return {myId: LocalStore.day(date)};
      rethrow;
    }
  }

  /// Yalnız kendi satırım: doğrudan tablo. Aile: family_day_prayers (sunucu Muaf'ı gizler); işlev bu sunucuda
  /// henüz yoksa (PGRST202 / 42883) eski yola düşülür. Ağ ve diğer hatalar olduğu gibi fırlatılır.
  static Future<List<Map<String, dynamic>>> _dayRows(List<String> userIds, String date) async {
    Future<List<Map<String, dynamic>>> direct() =>
        supa.from('daily_prayers').select().eq('prayer_date', date).inFilter('user_id', userIds);
    if (userIds.every((u) => u == myId)) return direct();
    try {
      final rows = await supa.rpc('family_day_prayers', params: {'p_date': date});
      return (rows as List).cast<Map<String, dynamic>>();
    } on PostgrestException catch (e) {
      if (e.code == 'PGRST202' || e.code == '42883') return direct();
      rethrow;
    }
  }

  /// Muaf haftasının başlangıcını sunucudaki kendi kayıtlarımdan bulur (oturum kapanınca ya da telefon
  /// değişince hafta kaybolmasın); gönderilmemiş işaretlerim üstüne konur, günler telefona da yazılır. Sunucuya ulaşılamazsa telefondaki
  /// kayıt geçerli kalır. En fazla yarım saatte bir sorulur. Dönüş: başlangıç değişti mi.
  static String? _muafCheckedUid;
  static DateTime? _muafCheckedAt;
  static Future<bool> syncMuafStart() async {
    if (isGuest) return false;
    final now = DateTime.now();
    final at = _muafCheckedAt;
    if (_muafCheckedUid == myId && at != null && now.difference(at) < const Duration(minutes: 30)) return false;
    final from = Notifications.dateKey(DateTime(now.year, now.month, now.day - Notifications.muafScanDays + 1));
    try {
      final rows = await supa
          .from('daily_prayers')
          .select('prayer_date, fajr, dhuhr, asr, maghrib, isha')
          .eq('user_id', myId)
          .gte('prayer_date', from)
          .lte('prayer_date', todayStr())
          .timeout(const Duration(seconds: 8));
      final days = {
        for (final r in rows)
          r['prayer_date'] as String: {for (final k in prayerKeys) k: PrayerStatusX.parse(r[k] as String?)},
      };
      _muafCheckedUid = myId;
      _muafCheckedAt = now;
      Map<String, PrayerStatus> dayOf(String d) => {...?days[d], ..._pendingFor(d)};
      // Okunan günler telefona da yazılır: durdurma kuralı (son elle Kıldı / Kılmadı) oturum açılınca ya da
      // başka telefonda eski günleri de görsün (yoksa durmuş hafta yeniden yazılır)
      for (final d in days.keys) {
        await LocalStore.saveDay(d, dayOf(d));
      }
      final start = Notifications.muafStartFrom(now, dayOf);
      final changed = await Notifications.applyServerStart(start, now);
      if (changed) unawaited(Notifications.reschedule()); // hafta sürüyor: hatırlatmalar susar
      return changed;
    } catch (e) {
      Log.warn('muaf haftası', e); // çevrimdışı: telefondaki başlangıç kullanılır
      return false;
    }
  }

  static Map<String, PrayerStatus> _pendingFor(String date) => {
        for (final o in LocalStore.queue())
          if (o['t'] == 'prayer' && o['date'] == date) o['key'] as String: PrayerStatusX.parse(o['status'] as String?),
      };

  /// Kaza özeti: userId -> [borç, ödenen]
  static Future<Map<String, List<int>>> kazaSummary(List<String> userIds) async {
    if (userIds.isEmpty) return {};
    final rows = await supa
        .from('kaza_summary')
        .select('user_id, owed, completed')
        .inFilter('user_id', userIds)
        .timeout(const Duration(seconds: 10));
    return {
      for (final r in rows)
        r['user_id'] as String: [
          (r['owed'] as num).toInt(),
          (r['completed'] as num).toInt(),
        ],
    };
  }

  /// Ebeveynin (reis / eşi) 15 yaş altı çocuklarının haftalık yıldızı: çocuk → (yıldız, tam gün, muaf vakit, hediye verildi).
  /// Yetki ve hafta kontrolü sunucuda (geçiş 58); günlük ayrıntı gelmez.
  static Future<Map<String, (int, int, int, bool)>> childWeek(String poolId, DateTime weekStart) async {
    final rows = await supa.rpc('child_week_stars', params: {
      'p_pool': poolId,
      'p_week_start': DateFormat('yyyy-MM-dd').format(weekStart),
    }).timeout(const Duration(seconds: 10));
    return {
      for (final r in (rows as List).cast<Map<String, dynamic>>())
        r['child_id'] as String: (
          (r['stars'] as num).toInt(),
          (r['full_days'] as num).toInt(),
          (r['excused'] as num).toInt(),
          r['given'] == true,
        ),
    };
  }

  /// "Hediye verildi": reis ve eşi için ortak işaret; kart o hafta için kalkar.
  static Future<void> markChildRewardGiven(String poolId, String childId, DateTime weekStart) => supa.rpc(
        'mark_child_reward_given',
        params: {'p_pool': poolId, 'p_child': childId, 'p_week_start': DateFormat('yyyy-MM-dd').format(weekStart)},
      ).timeout(const Duration(seconds: 10));

  /// Üye olunan havuz kimlikleri (önbellekli; havuz değişince [invalidatePools]).
  static List<String>? _poolIds;
  static void invalidatePools() => _poolIds = null;
  static Future<List<String>> myPoolIds() async {
    if (isGuest) return [];
    return _poolIds ??= (await myPools()).map((p) => p.id).toList();
  }

  /// Son buluta gönderim internet/sunucu yüzünden başarısız oldu mu (başarılı gönderimde ya da
  /// bekleyen kayıt kalmayınca sıfırlanır).
  static bool offline = false;

  /// Sunucu bir kaydı kalıcı olarak reddettiğinde artar; ekran "kaydedilemedi" bilgisini gösterir.
  static final rejectNotice = ValueNotifier<int>(0);

  /// Muaf haftası geri alındı: [from] gününden beri otomatik yazılan Muaf'lar (sunucunun kabul ettiği
  /// günlerde) Bekliyor'a döner; önceki haftanınkiler kalır. [keep] gününün Muaf'ları kalır ve elle işaret
  /// sayılır (kullanıcı kararı, 5 Ara 2026: geçmiş gün sıfırlanınca bugünün Muaf'ları silinmez).
  static Future<void> _undoAutoMuaf(String from, {String? keep}) async {
    final now = DateTime.now();
    for (final slot in Notifications.autoMuafSlots()) {
      final i = slot.indexOf('|');
      final date = slot.substring(0, i), key = slot.substring(i + 1);
      if (date.compareTo(from) < 0) continue;
      if (date == keep) {
        await Notifications.markAutoMuaf(date, key, false);
        continue;
      }
      if (isPrayerDateWritable(date, now) && LocalStore.day(date)[key] == PrayerStatus.excused) {
        await setPrayer(key: key, status: PrayerStatus.none, date: date); // elle yazım kaydı da siler
      } else {
        await Notifications.markAutoMuaf(date, key, false);
      }
    }
  }

  /// Bir vakti kaydeder. Önce telefona yazılır; buluta yazma 20 sn sonra, aile bildirimi yazımdan sonra
  /// son duruma göre yapılır (hızlı değiştirmelerde tek yazma, tek bildirim). İnternet yoksa kayıt
  /// telefonda bekler ve bağlantı gelince arka planda otomatik gönderilir. Kullanıcıya uyarı
  /// gösterilmez; ekrandaki küçük simge bekliyor (⏳) / bulutta (☁️✓) durumunu sessizce gösterir.
  /// Dönüş: true = çevrimiçi, kayıt birazdan buluta gidecek; false = misafir ya da şu an çevrimdışı.
  static Future<bool> setPrayer({
    required String key,
    required PrayerStatus status,
    String? date,
    bool autoMuaf = false, // Muaf haftasında otomatik yazım (haftayı başlatmaz)
  }) async {
    // Gezinti (misafir) modunda kayıt yapılmaz. Ekranlar zaten giriş penceresi gösterir; burası son güvence.
    if (isGuest) return false;
    final day = date ?? todayStr();
    final before = Notifications.manualDays(LocalStore.day, Notifications.autoMuafSlots())(day);
    await LocalStore.setPrayer(day, key, status);
    await LocalStore.enqueue({'t': 'prayer', 'date': day, 'key': key, 'status': status.code});
    await Notifications.markAutoMuaf(day, key, autoMuaf); // kullanıcı dokununca vakit kendi işareti olur
    final after = Notifications.manualDays(LocalStore.day, Notifications.autoMuafSlots())(day);
    CumaReminder.onMarked(day, key, status); // erkeklere peş peşe 3. Cuma uyarısı
    AllPrayed.onMarked(uid: myId, day: day, today: todayStr(), status: status); // 5 vakit tamam: teşvik
    // Vakit işaretlendi (Kıldı / Kılmadı / Muaf): "kıldın mı?" gitmesin
    if (day == todayStr() && status != PrayerStatus.none) unawaited(Notifications.cancelFollowUp(DateTime.now(), key));
    // Elle işaret Muaf haftasını başlatabilir, durdurabilir ya da geri alabilir (otomatik yazım değiştirmez)
    final muaf = autoMuaf ? null : await Notifications.onManualMark(DateTime.parse(day), before, after);
    // Hafta başladı/bittiyse hemen, bugünün diğer işaretlerinde kısa gecikmeyle hatırlatmalar yeniden kurulur
    if (muaf?.changed ?? false) {
      unawaited(Notifications.reschedule());
    } else if (day == todayStr()) {
      Notifications.rescheduleSoon();
    }
    final undoFrom = muaf?.undoFrom;
    if (undoFrom != null) {
      // Geçmiş gün sıfırlandı: bugünün Muaf'ları kalır; bugünde 2 Muaf varsa hafta bugünden yeniden başlar
      final today = todayStr();
      await _undoAutoMuaf(undoFrom, keep: day == today ? null : today);
      final t = LocalStore.day(today);
      if (day != today && Notifications.muafDay(t)) {
        await Notifications.onManualMark(DateTime.parse(today), const {}, t);
        unawaited(Notifications.reschedule());
      }
    }
    final id = '$day|$key';
    if (day == todayStr()) _pendingAnnounce.add(id);
    // Buluta yazma 20 sn sonra; aile bildirimi yazım sunucuya ulaşınca (syncNow, son duruma göre, tek sefer).
    // Sıra önemli: aile ekranı bildirim gelince kaydı sunucudan yeniden okur (Muaf C, geçiş 62).
    _writeTimers.remove(id)?.cancel();
    _writeTimers[id] = Timer(const Duration(seconds: 20), () {
      _writeTimers.remove(id);
      // Ayarlar'daki "Birazdan gönderilecek" gönderim başarısız olsa da "telefonda bekliyor"a geçsin
      LocalStore.queueChanged.value++;
      unawaited(syncNow());
    });
    return !offline;
  }

  static final Map<String, Timer> _writeTimers = {};

  /// Bekleme süresi (20 sn) dolmamış, birazdan gönderilecek namaz işareti sayısı (Ayarlar'daki
  /// "Verilerin" kutusu bunları "telefonda bekliyor" saymaz).
  static int scheduledPrayers() => LocalStore.queue()
      .where((o) => o['t'] == 'prayer' && _writeTimers.containsKey('${o['date']}|${o['key']}'))
      .length;

  /// "Son gönderim" saatini yazar; arada çıkış/hesap değişimi olduysa yazmaz (başka hesaba geçmesin).
  static Future<void> _markSynced(String type, String uid) async {
    if (_stopSync || isGuest || myId != uid) return;
    // Yalnızca bilgi amaçlı: yazılamazsa gönderilmiş kayıt hata sayılmasın
    try {
      await LocalStore.markSynced(type);
    } catch (_) {}
  }
  static final Set<String> _pendingAnnounce = {};
  static final Map<String, String> _announced = {};
  static Timer? _retry;
  static bool _syncing = false;

  /// Bekleyen kayıtları buluta yazar, sonra aile bildirimlerini gönderir.
  /// Gönderilemeyen kalırsa 20 saniyede bir arka planda tekrar dener.
  /// Elle "şimdi gönder": syncNow ile aynı kilidi kullanır. Dönüş: gönderilen kayıt sayısı.
  static Future<int> syncNowCount() async {
    // Başka bir gönderim sürüyorsa önce o biter (yoksa "0 gönderildi" görünürdü)
    for (var t = 0; _syncing && t < 150; t++) {
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    final before = LocalStore.pendingCount;
    await syncNow();
    final after = LocalStore.pendingCount;
    return before > after ? before - after : 0;
  }

  /// Gönderim sürerken gelen istek kaybolmasın: mevcut tur bitince bir tur daha çalışır
  /// (aksi halde 20 sn'lik zamanlayıcı tam o sırada dolarsa kayıt bir sonraki açılışa kadar beklerdi).
  static bool _again = false;

  /// Yönetim ekranı için hesabın açtığı uygulama sürümü sunucuya yazılır (geçiş 56; zamanı sunucu koyar).
  /// Açılışı bekletmez; hata olursa sessizce geçer (hata raporu üretmez).
  static Future<void> reportAppVersion() async {
    if (isGuest) return;
    try {
      final i = await PackageInfo.fromPlatform();
      await supa.rpc('report_app_version', params: {
        'p_version': i.version,
        'p_build': (int.tryParse(i.buildNumber) ?? 0) % 1000,
      }).timeout(const Duration(seconds: 10));
    } catch (_) {}
  }

  static Future<void> syncNow() async {
    if (_stopSync) return;
    if (isGuest) return;
    if (_syncing) {
      _again = true;
      return;
    }
    _syncing = true;
    _again = false;
    try {
      await flushQueue();
      if (LocalStore.pendingCount > _writeTimers.length) {
        _retry ??= Timer.periodic(const Duration(seconds: 20), (_) => syncNow());
        return;
      }
      _retry?.cancel();
      _retry = null;
      // Kaydı sunucuya ulaşmış (bekleme süresi bitmiş) işaretlerin aile bildirimleri
      for (final id in _pendingAnnounce.toList()) {
        if (_writeTimers.containsKey(id)) continue; // önce kayıt sunucuya yazılır
        final parts = id.split('|');
        if (await _announce(parts[0], parts[1])) _pendingAnnounce.remove(id);
      }
      if (_pendingAnnounce.isNotEmpty) _ensureRetry();
    } finally {
      _syncing = false;
      if (_again && !_stopSync) {
        _again = false;
        unawaited(syncNow());
      }
    }
  }

  static void _ensureRetry() => _retry ??= Timer.periodic(const Duration(seconds: 20), (_) => syncNow());

  /// Aileye bildirim: son duruma göre bir kez (aynı durum tekrar bildirilmez).
  /// true: gönderildi ya da gönderilecek bir şey yok; false: internet yüzünden gönderilemedi.
  static Future<bool> _announce(String day, String key) async {
    if (isGuest || day != todayStr()) return true;
    final id = '$day|$key';
    final status = LocalStore.day(day)[key] ?? PrayerStatus.none;
    final type = switch (status) {
      PrayerStatus.prayed => 'PRAYED',
      PrayerStatus.missed => 'MISSED',
      _ => null,
    };
    if (type == null || _announced[id] == type) return true;
    // Zaman aşımı: bağlantı yarı açık kalırsa gönderim sonsuza dek beklemesin (beklerse bütün
    // senkron durur ve bekleyen kayıtlar gitmez)
    Future<void> send() async {
      final pools = await myPoolIds().timeout(const Duration(seconds: 10));
      if (pools.isEmpty) return;
      await supa.from('pool_events').insert([
        for (final p in pools)
          {'pool_id': p, 'sender_id': myId, 'event_type': type, 'prayer': key.toUpperCase()},
      ]).timeout(const Duration(seconds: 10));
    }

    try {
      try {
        await send();
      } catch (e) {
        if (e.toString().contains('rate_limited')) rethrow;
        // Havuz değişmiş olabilir (başka havuza katıldı / çıkarıldı): önbelleği yenile, bir kez daha dene
        invalidatePools();
        await send();
      }
      _announced[id] = type;
      unawaited(Log.clear('aile')); // başarılı gönderim: eski hata kaydı ekranda kalmasın
      return true;
    } catch (e) {
      if (e.toString().contains('rate_limited')) return true;
      Log.warn('aile', e);
      _ensureRetry();
      return false;
    }
  }

  /// Çıkış sırasında true: süren gönderim bir sonraki kayıtta durur (başka hesaba yazılmasın).
  static bool _stopSync = false;

  static Future<int> flushQueue() async {
    if (isGuest || _stopSync) return 0;
    // Gönderim başladığı andaki hesap: arada çıkış/hesap değişimi olursa döngü durur
    final uid = myId;
    final q = LocalStore.queue();
    if (q.isEmpty) offline = false;
    var sent = 0;
    var i = 0;
    while (i < q.length) {
      if (_stopSync || isGuest || myId != uid) break;
      final o = q[i];
      // 20 saniyelik bekleme süresi dolmamış işaretler henüz gönderilmez
      if (o['t'] == 'prayer' && _writeTimers.containsKey('${o['date']}|${o['key']}')) {
        i++;
        continue;
      }
      // Düzenleme süresi geçmiş gün (uzun çevrimdışı kalma): sunucu kabul etmez, beklemeden çıkarılır
      if (o['t'] == 'prayer' && !isPrayerDateWritable(o['date'] as String, DateTime.now())) {
        await LocalStore.removeOp(o);
        i++;
        rejectNotice.value++;
        continue;
      }
      try {
        if (o['t'] == 'prayer') {
          await supa.from('daily_prayers').upsert(
            {'user_id': uid, 'prayer_date': o['date'], o['key'] as String: o['status']},
            onConflict: 'user_id,prayer_date',
          ).timeout(const Duration(seconds: 10));
        } else if (o['t'] == 'kaza') {
          await _sendLatestKaza(o['type'] as String);
        }
        // Önce "son gönderim" saati (yalnızca hâlâ aynı hesapsa), sonra kuyruktan silme:
        // silme ekranı yeniler, yenilenen ekran güncel saati görür.
        // Arada çıkış/hesap değişimi olduysa kuyruğa dokunma: yeni hesabın aynı kaydı silinmesin
        if (_stopSync || isGuest || myId != uid) break;
        if (o['t'] == 'prayer') await _markSynced('prayer', uid);
        await LocalStore.removeOp(o);
        i++;
        sent++;
        offline = false;
      } catch (e) {
        Log.warn('senkron', e);
        if (_stopSync || isGuest || myId != uid) break; // çıkış sırasında gelen hata ret sayılmaz
        var rejected = classifySyncError(e) == SyncFailure.rejected;
        if (isAuthError(e)) {
          // Yetki hatası: oturum düşmüş olabilir. Yalnızca oturum geçerliyken sayılır (süresi dolmuş
          // oturumda kayıtlar silinmez, giriş düzelince gönderilir); geçerli oturumda 5 kez üst üste
          // gelirse kalıcı ret sayılır.
          final session = supa.auth.currentSession;
          if (session != null && !session.isExpired) {
            final tries = ((o['a'] as num?)?.toInt() ?? 0) + 1;
            final still = await LocalStore.updateOp(o, 'a', tries);
            rejected = still && tries >= maxAuthRetries;
          }
        }
        if (rejected) {
          // Sunucu kalıcı olarak reddetti: tekrar denemek sonsuz döngü olur ve arkadaki kayıtları
          // bekletir. Bu kayıt kuyruktan çıkarılır, kullanıcıya "kaydedilemedi" bilgisi verilir.
          await LocalStore.removeOp(o);
          if (o['t'] == 'kaza') await _restoreKazaFromCloud(o['type'] as String);
          i++;
          rejectNotice.value++;
          continue;
        }
        offline = true;
        break;
      }
    }
    return sent;
  }

  /// Kişinin tüm namaz kayıtları (Karne'nin birikimli rozetleri için). Sunucu her istekte en çok belli
  /// sayıda satır döndürür; boş sayfa gelene dek tarih sırasıyla sayfa sayfa okunur. Misafirde son 400 gün.
  static Future<Map<String, Map<String, PrayerStatus>>> myAll() async {
    if (isGuest) {
      final now = DateTime.now();
      return myRange(now.subtract(const Duration(days: 399)), now);
    }
    final out = <String, Map<String, PrayerStatus>>{};
    for (var from = 0;;) {
      final rows = await supa
          .from('daily_prayers')
          .select('prayer_date, fajr, dhuhr, asr, maghrib, isha')
          .eq('user_id', myId)
          .order('prayer_date')
          .range(from, from + 999)
          .timeout(const Duration(seconds: 12));
      if (rows.isEmpty) break;
      for (final r in rows) {
        out[r['prayer_date'] as String] = {for (final k in prayerKeys) k: PrayerStatusX.parse(r[k] as String?)};
      }
      from += rows.length;
    }
    return out;
  }

  /// Kendi namaz kayıtlarım (tarih aralığı).
  static Future<Map<String, Map<String, PrayerStatus>>> myRange(DateTime from, DateTime to) async {
    String f(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
    if (isGuest) {
      final out = <String, Map<String, PrayerStatus>>{};
      for (var d = from; !d.isAfter(to); d = d.add(const Duration(days: 1))) {
        final m = LocalStore.day(f(d));
        if (m.isNotEmpty) out[f(d)] = m;
      }
      return out;
    }
    final rows = await supa
        .from('daily_prayers')
        .select('prayer_date, fajr, dhuhr, asr, maghrib, isha')
        .eq('user_id', myId)
        .gte('prayer_date', f(from))
        .lte('prayer_date', f(to))
        .timeout(const Duration(seconds: 12));
    return {
      for (final r in rows)
        r['prayer_date'] as String: {
          for (final k in prayerKeys) k: PrayerStatusX.parse(r[k] as String?),
        },
    };
  }

  // ---- Kaza (detay sadece sahibine görünür) ----
  static Future<Map<String, (int, int)>> myKaza() async {
    if (isGuest) return LocalStore.kaza();
    try {
      final rows = await supa
          .from('kaza_prayers')
          .select('prayer_type, owed_count, completed_count')
          .eq('user_id', myId)
          .timeout(const Duration(seconds: 10)); // internet yoksa beklemeden telefondaki sayılar
      final out = {
        for (final r in rows)
          r['prayer_type'] as String: (
            (r['owed_count'] as num).toInt(),
            (r['completed_count'] as num).toInt(),
          ),
      };
      for (final o in LocalStore.queue().where((o) => o['t'] == 'kaza')) {
        out[o['type'] as String] = ((o['o'] as num).toInt(), (o['c'] as num).toInt());
      }
      return out;
    } catch (_) {
      return LocalStore.kaza();
    }
  }

  static Future<void> _upsertKaza(String type, int owed, int completed) => supa.from('kaza_prayers').upsert({
        'user_id': myId,
        'prayer_type': type,
        'owed_count': owed,
        'completed_count': completed,
        'updated_at': DateTime.now().toUtc().toIso8601String(),
      }, onConflict: 'user_id,prayer_type');

  /// Reddedilen kaza değişikliğinden sonra telefondaki sayıyı buluttaki değere döndürür
  /// (bulut okunamazsa dokunulmaz; bir sonraki açılışta düzelir).
  static Future<void> _restoreKazaFromCloud(String type) async {
    final uid = myId;
    try {
      final cloud = await myKaza().timeout(const Duration(seconds: 10));
      if (_stopSync || myId != uid) return; // arada çıkış yapıldı: başka hesabın önbelleğine yazma
      final (o, c) = cloud[type] ?? (0, 0);
      await LocalStore.saveKaza(type, o, c);
    } catch (e) {
      Log.warn('kaza', e);
    }
  }

  /// Kaza gönderimleri sırayla yapılır (aynı anda iki gönderim olmaz): hızlı art arda değişiklikte
  /// eski sayı yenisinden sonra buluta yazılıp onu ezemez.
  static Future<void> _kazaChain = Future.value();

  /// Bu türün telefondaki kuyrukta bekleyen en son sayısını buluta yazar; başarılıysa kuyruktan
  /// siler. Bu sırada yeni bir değişiklik geldiyse o kuyrukta kalır ve ayrıca gönderilir.
  static Future<void> _sendLatestKaza(String type) {
    Future<void> run() async {
      final uid = myId;
      final op = latestKazaOp(LocalStore.queue(), type);
      if (op == null) return;
      await _upsertKaza(type, (op['o'] as num).toInt(), (op['c'] as num).toInt())
          .timeout(const Duration(seconds: 10));
      if (_stopSync || isGuest || myId != uid) return; // arada çıkış yapıldı: yeni hesabın kuyruğu silinmez
      await _markSynced('kaza', uid);
      await LocalStore.removeOp(op);
    }

    final r = _kazaChain.then((_) => run());
    _kazaChain = r.then((_) {}, onError: (_) {});
    return r;
  }

  static Future<void> saveKaza(String type, int owed, int completed, {bool announce = false}) async {
    // 1) Telefona yaz  2) telefondaki kuyruğa ekle  3) buluta gönder  4) başarılıysa kuyruktan sil.
    // Gönderim sırasında internet kesilir ya da uygulama kapanırsa değişiklik kuyrukta kalır,
    // internet gelince (ya da uygulama tekrar açılınca) otomatik gönderilir.
    // Gezinti (misafir) modunda kayıt yapılmaz (ekranlar giriş penceresi gösterir; burası son güvence)
    if (isGuest) return;
    final prev = LocalStore.kaza()[type];
    await LocalStore.saveKaza(type, owed, completed);
    final op = <String, dynamic>{'t': 'kaza', 'type': type, 'o': owed, 'c': completed};
    await LocalStore.enqueue(op);
    try {
      await _sendLatestKaza(type);
      offline = false;
    } catch (e) {
      Log.warn('kaza', e);
      if (classifySyncError(e) == SyncFailure.rejected) {
        // Sunucu kabul etmedi: telefondaki sayı eski değerine döner, ekran "Kaydedilemedi" der
        await LocalStore.removeOp(op);
        final (o0, c0) = prev ?? (0, 0);
        await LocalStore.saveKaza(type, o0, c0);
        rethrow;
      }
      offline = true;
      _ensureRetry();
      return;
    }
    if (!announce) return;
    // Hangi vaktin kaza edildiği paylaşılmaz; sadece "kaza kıldı" olayı.
    Future<void> send() async {
      final pools = await myPoolIds();
      if (pools.isEmpty) return;
      await supa.from('pool_events').insert([
        for (final p in pools) {'pool_id': p, 'sender_id': myId, 'event_type': 'KAZA'},
      ]);
    }

    try {
      await send();
    } catch (e) {
      if (e.toString().contains('rate_limited')) return;
      invalidatePools(); // havuz değişmiş olabilir
      try {
        await send();
      } catch (e2) {
        Log.warn('aile', e2);
      }
    }
  }

  /// Hesabımı ve bütün verilerimi kalıcı olarak siler.
  static Future<void> deleteMyAccount() async {
    final uid = myId;
    await supa.rpc('delete_my_account');
    await Push.unregister(signOut: true); // bu telefonun adresi de iptal edilir (hata silmeyi engellemez)
    await signOut(keepPending: false);
    LocalStore.dropParked(uid);
  }

  /// Oturumu kapatır ve bu hesabın telefondaki kişisel verilerini siler (aynı telefonda başka hesap
  /// açılınca önceki hesabın kaydı ona yazılmasın / görünmesin).
  /// [keepPending]: gönderilmemiş kayıtlar bu hesap adına telefonda saklanır, aynı hesapla tekrar
  /// girince gönderilir (hesap silmede false).
  static Future<void> signOut({bool keepPending = true}) async {
    // Süren gönderim önce durdurulur (en fazla 5 sn beklenir), sonra telefondaki veri silinir
    _stopSync = true;
    try {
      for (var t = 0; _syncing && t < 50; t++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
      }
      resetUserCache();
      await DataExport.cleanup(); // dışa aktarılmış veri dosyası başka hesaba kalmasın
      // Bekleyen kayıtlar bu hesap adına saklanır ve diske yazılması beklenir. Yazılamazsa kuyruk
      // silinmez (kayıt kaybolmaz); sahibi de durur, başka hesap girerse önce yeniden saklanır.
      // Oturum zaten düşmüşse (myId 'local') kayıtlar telefondaki sahibin adına saklanır
      final uid = myId != 'local' ? myId : (LocalStore.owner ?? '');
      final parked = !keepPending || LocalStore.pendingCount == 0 || (uid.isNotEmpty && await LocalStore.parkPending(uid));
      if (!parked) Log.warn('hesap', 'bekleyen kayıtlar saklanamadı; kuyruk telefonda bırakıldı');
      LocalStore.wipeUserData(keepQueue: !parked);
      await supa.auth.signOut();
    } finally {
      _stopSync = false;
    }
  }

  /// Bellekteki hesaba bağlı önbellek ve zamanlayıcıları sıfırlar (hesap değişince / çıkışta).
  static void resetUserCache() {
    AllPrayed.cancel();
    unawaited(Notifications.scheduleKidAgeCheck(false)); // reis hatırlatması başka hesaba kalmasın
    Pro.reset();
    _myName = null;
    _poolIds = null;
    _muafCheckedUid = null; // yeni oturumda Muaf haftası sunucudan yeniden bulunur
    _muafCheckedAt = null;
    for (final t in _writeTimers.values) {
      t.cancel();
    }
    _writeTimers.clear();
    _pendingAnnounce.clear();
    _announced.clear();
    _retry?.cancel();
    _retry = null;
    offline = false;
  }

  // ---- Olaylar ----
  /// [targetId] verilirse dua yalnızca o kişiye gider; verilmezse tüm aileye.
  static Future<void> sendDua(String poolId, String message, {String? targetId}) async {
    await supa.from('pool_events').insert({
      'pool_id': poolId,
      'sender_id': myId,
      'event_type': 'DUA',
      'message': message,
      if (targetId != null) 'target_id': targetId,
    });
  }
}
