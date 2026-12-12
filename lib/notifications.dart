import 'dart:async';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

import 'content/approaching_quotes.dart';
import 'content/daily_content.dart';
import 'lang.dart';
import 'data.dart' show isGuest, todayStr;
import 'local_store.dart';
import 'prayer_times.dart';
import 'dini_gunler.dart';
import 'pro.dart';
import 'log.dart';
import 'models.dart';
import 'settings.dart';

/// Vakit hatırlatmaları ve mübarek gün bildirimleri (cihaz içinde zamanlanır,
/// sunucuya hiçbir şey gönderilmez).
/// Geri alınan Muaf haftasında otomatik yazılmış bir vakte ne yapılır: dokunulmaz / yalnız otomatik kaydı
/// silinir (Muaf kalır) / Bekliyor'a döner.
enum MuafUndo { skip, unmark, reset }

class Notifications {
  static final _plugin = FlutterLocalNotificationsPlugin();
  static Future<void>? _initF;

  // Kanal adları seçilen dilde (Android ayarlarında görünür)
  static AndroidNotificationDetails get _prayerChannel => AndroidNotificationDetails(
    'vakit_hatirlatma',
    t('Vakit hatırlatmaları', 'Prayer reminders'),
    channelDescription: t('Namaz vaktinden önce hatırlatma', 'Reminder before each prayer time'),
    importance: Importance.high,
    priority: Priority.high,
  );

  static AndroidNotificationDetails get _contentChannel => AndroidNotificationDetails(
    'gunluk_icerik',
    t('Mübarek günler', 'Blessed days'),
    channelDescription: t('Mübarek günlerden bir gün önce hatırlatma', 'A reminder the day before blessed days'),
    importance: Importance.defaultImportance,
  );

  static AndroidNotificationDetails get _familyChannel => AndroidNotificationDetails(
    'aile_olaylari',
    t('Aile bildirimleri', 'Family notifications'),
    channelDescription: t('Aileden biri namaz kılınca veya dua gönderince', 'When a family member prays or sends a dua'),
    importance: Importance.high,
    priority: Priority.high,
  );

  /// Anında bildirim (aile olayları).
  /// [force]: zorunlu sistem bildirimi ("seni bekliyor", geçiş 75): ücretsizde de gösterilir.
  static Future<void> showFamily(int id, String title, String body, {bool force = false}) async {
    if (Pro.isDemo && !force) return; // demo: bildirim yok
    try {
      await init();
      await _plugin.show(
        id: 1000 + (id % 100000),
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _familyChannel.channelId,
            _familyChannel.channelName,
            channelDescription: _familyChannel.channelDescription,
            importance: Importance.high,
            priority: Priority.high,
            // Kilit ekranında içerik: kullanıcının tercihine göre
            visibility: AppSettings.lockScreen ? NotificationVisibility.public : NotificationVisibility.private,
          ),
        ),
      );
    } catch (e) {
      Log.warn('bildirim', e);
    }
  }

  /// Kişiye özel hatırlatma (ör. Cuma uyarısı) — aile bildirimlerinden ayrı kanal.
  static Future<void> showSpecial(int id, String title, String body) async {
    if (Pro.isDemo) return; // demo: Cuma uyarısı dahil hiçbir bildirim yok
    try {
      await init();
      await _plugin.show(
        id: id,
        title: title,
        body: body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            'ozel_hatirlatma',
            t('Özel hatırlatmalar', 'Personal reminders'),
            channelDescription: t('Cuma namazı gibi kişiye özel hatırlatmalar', 'Personal reminders such as Friday prayer'),
            importance: Importance.high,
            priority: Priority.high,
            styleInformation: BigTextStyleInformation(body),
            visibility: AppSettings.lockScreen ? NotificationVisibility.public : NotificationVisibility.private,
          ),
        ),
      );
    } catch (e) {
      Log.warn('bildirim', e);
    }
  }

  /// Reise yıllık "15 yaş altı simgesi" kontrolü: her yıl 11 Ocak 20:00. Kimlik 400 yönetilen aralığın
  /// dışında (vakit hatırlatmaları yeniden kurulurken silinmez). [on] false ya da ücretsizde kaldırılır.
  static const kidAgeCheckId = 400;
  static Future<void> scheduleKidAgeCheck(bool on) async {
    try {
      await init();
      if (!on || Pro.isDemo) {
        await _plugin.cancel(id: kidAgeCheckId);
        return;
      }
      await _schedule(kidAgeCheckId, t('🌱 Çocukların yaşını kontrol et', '🌱 Check your children\'s ages'),
          t('Yeni yıl geldi. Aile sekmesinde "15 yaş altı" simgeli çocuklarının hâlâ 15 yaşından küçük olduğunu kontrol et; büyüyenin simgesini değiştir.',
              'A new year has begun. On the Family tab, check that children with the "under 15" icon are still under 15; change the icon of any who have grown up.'),
          kidAgeCheckAt(DateTime.now()), _familyChannel);
    } catch (e) {
      Log.warn('yaş hatırlatması', e);
    }
  }

  /// Bir sonraki 11 Ocak 20:00 (kullanıcı kararı).
  static DateTime kidAgeCheckAt(DateTime now) {
    final at = DateTime(now.year, 1, 11, 20);
    return at.isAfter(now) ? at : DateTime(now.year + 1, 1, 11, 20);
  }

  static Future<void> init() => _initF ??= _init();

  static Future<void> _init() async {
    tzdata.initializeTimeZones();
    tz.setLocalLocation(tz.getLocation('Europe/Istanbul'));
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
      ),
    );
    // FCM bildirimleri (uygulama kapalıyken) bu kanala düşer; önceden oluşturulmalı
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(AndroidNotificationChannel(
          'aile_olaylari',
          t('Aile bildirimleri', 'Family notifications'),
          description: t('Aileden biri namaz kılınca veya dua gönderince', 'When a family member prays or sends a dua'),
          importance: Importance.high,
        ));
    // Kanal eskiden "Günün ayeti ve hadisi" adıyla kuruldu (12:00 bildirimi 11 Ara 2026'da kaldırıldı);
    // var olan kanalın görünen adı ve açıklaması ancak açıkça yeniden oluşturulunca güncellenir.
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.createNotificationChannel(AndroidNotificationChannel(
          'gunluk_icerik',
          t('Mübarek günler', 'Blessed days'),
          description: t('Mübarek günlerden bir gün önce hatırlatma', 'A reminder the day before blessed days'),
          importance: Importance.defaultImportance,
        ));
  }

  static Future<void> requestPermission() async {
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestNotificationsPermission();
  }

  /// Bildirim izni açık mı?
  static Future<bool> enabled() async {
    try {
      await init();
      return await _plugin
              .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
              ?.areNotificationsEnabled() ??
          true;
    } catch (_) {
      return true;
    }
  }

  /// Bildirim izinleri ekranındaki "Test bildirimi gönder".
  static Future<void> showTest() async {
    try {
      await init();
      await _plugin.show(
        id: 9999,
        title: t('🔔 Test bildirimi', '🔔 Test notification'),
        body: t('Bildirimler bu telefonda çalışıyor ✓', 'Notifications work on this phone ✓'),
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            _familyChannel.channelId,
            _familyChannel.channelName,
            channelDescription: _familyChannel.channelDescription,
            importance: Importance.high,
            priority: Priority.high,
          ),
        ),
      );
    } catch (e) {
      Log.warn('bildirim', e);
    }
  }

  /// Vakit hatırlatmalarının dakikası dakikasına gelmesi için "Alarm ve hatırlatıcılar" izni (Android 12+).
  static Future<bool> exactAllowed() async =>
      await _plugin
          .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
          ?.canScheduleExactNotifications() ??
      false;

  static Future<void> requestExact() async {
    await _plugin
        .resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>()
        ?.requestExactAlarmsPermission();
  }

  static bool _exact = false;

  /// Bu sınıfın kurduğu hatırlatma kimlikleri: 1–99 vakit, 200–249 "kıldın mı?",
  /// 300–399 mübarek gün. 100–199 kaldırılan 12:00 "günün ayeti" bildirimiydi (11 Ara 2026); eski
  /// sürümden kurulu kalanlar iptal edilsin diye aralıkta tutulur. Yeniden kurarken yalnızca bunlar iptal edilir (başka bildirimlere dokunulmaz).
  static bool isManagedId(int id) => (id >= 1 && id <= 249) || (id >= 300 && id <= 399);

  /// Vakit girişinden bu kadar dakika sonra "kıldın mı?" bildirimi gider.
  static const followUpMinutes = 33;

  /// "Kıldın mı?" kimliği (200–249): tarihe bağlıdır; uygulama günlerce açılmasa da bugünün kimliği doğru kalır.
  /// 10 günlük kurulum penceresinde çakışma olmaz.
  static int followUpId(DateTime day, int prayerIndex) =>
      200 + (DateTime.utc(day.year, day.month, day.day).difference(DateTime.utc(2020)).inDays % 10) * 5 + prayerIndex;

  /// "Kıldın mı?" metni. Misafir işaretleyemez: ona giriş yapmayı önerir (giriş/çıkışta yeniden kurulur).
  static String followUpBody({required bool guest}) => guest
      ? t('Giriş yaparsan kıldığın vakitleri işaretleyip ailenle birlikte takip edebilirsin. Henüz kılmadıysan vakit devam ediyor, haydi. 🌿',
          'Sign in to mark the prayers you have prayed and follow along with your family. If not yet, there is still time. Come, let us pray. 🌿')
      : t('Kıldıysan "Kıldı" diye işaretle, Allah kabul etsin. Henüz kılmadıysan vakit devam ediyor, haydi. 🌿',
          'If you have prayed, mark it as prayed, may Allah accept it. If not yet, there is still time. Come, let us pray. 🌿');

  /// Muaf haftası (kullanıcı kararı, 8 Ara 2026): kullanıcı BUGÜNÜN tarihinde en az 2 vakti kendisi Muaf
  /// işaretlerse hafta başlar: bugün dahil 7 gün (kullanıcı kararı, 12 Ara 2026; 9 Ara'da 5, önceden bugün + 7 gün) "N dakika kaldı" ve "kıldın mı?" bildirimleri kurulmaz
  /// (aile ve mübarek gün bildirimleri sürer), vakti giren boş vakitlere otomatik Muaf yazılır.
  /// Hafta sürerken bugünün tarihinde 2 vakit Kıldı / Kılmadı işaretlenirse (karışık olabilir) hafta bozulur:
  /// hatırlatmalar hemen geri gelir, otomatik yazım durur, yazılmış Muaf'lar kalır. Başlangıç gününde hafta
  /// başlamadan önce konmuş Kıldı / Kılmadı'lar sayılmaz (işaretin konduğu ana bakılır). Aynı gün işaret geri
  /// alınırsa (2'nin altına inerse) hafta sürer; gün geçince bozulma kesinleşir. Başlangıç günü bugünse ve
  /// Muaf 2'nin altına inerse hafta geri alınır, bugün otomatik yazılanlar Bekliyor'a döner. Geçmiş güne
  /// konan ya da oradan kaldırılan hiçbir işaret haftayı başlatmaz, bozmaz, geri almaz. Durum (başlangıç ve
  /// bozulma günü) telefonda ve sunucuda açık kayıttır (`muaf_week`, geçiş 67; [muafState], [applyServerState]):
  /// oturum kapanınca ya da telefon değişince hafta kaybolmaz. Namaz kayıtlarından tahmin edilmez.
  static const muafDays = 7; // başlangıç günü dahil toplam gün (kullanıcı kararı, 12 Ara 2026; önce 5)

  /// Eski sürümde (5 gün kuralı) başlamış hafta 5 gün kalır (kullanıcı kararı, 12 Ara 2026): yeni sürüm ilk açılışta
  /// telefonda kayıtlı başlangıcı bir kez "eski" diye işaretler ([markLegacyMuafWeek]); yalnız o hafta 5 gün sayılır,
  /// sonra başlayanlar [muafDays]. Yoksa güncelleyince bitmiş haftanın 6. ve 7. günlerine yanlışlıkla Muaf yazılırdı.
  static const _kLegacy = 'muaf.legacy5', _kLenInit = 'muaf.lenInit';
  static const legacyMuafDays = 5;

  /// [start] haftasının gün sayısı (başlangıç dahil).
  static int muafDaysFor(DateTime start) {
    try {
      if (AppSettings.prefs.getString(_kLegacy) == dateKey(start)) return legacyMuafDays;
    } catch (_) {
      // ayarlar yüklenmeden (saf kural testleri): yeni kural
    }
    return muafDays;
  }

  /// Uygulama açılışında bir kez: telefonda eski sürümden kalan hafta varsa 5 gün sayılsın diye işaretlenir.
  /// Demoda işaretlenmez (demo zaten 7 gün kuralıyla çalışıyordu).
  static Future<void> markLegacyMuafWeek({bool demo = kTestChannel}) async {
    final p = AppSettings.prefs;
    if (p.getBool(_kLenInit) ?? false) return;
    final start = p.getString(_kStart);
    if (!demo && start != null && start.isNotEmpty) await p.setString(_kLegacy, start);
    await p.setBool(_kLenInit, true);
  }

  /// Muaf haftasının başlangıcı her değiştiğinde (başladı, geri alındı, sunucudan geldi) artar: ekran
  /// "bu oturumda otomatik yazıldı" listesini sıfırlar (geri alınıp yeniden başlayan hafta yine yazılsın).
  /// Bozulma ve bozulmanın geri alınması artırmaz: kullanıcının Bekliyor'a çevirdiği vakit yeniden yazılmasın.
  static int muafEpoch = 0;
  static const _kStart = 'muaf.start', _kAuto = 'muaf.auto', _kBroken = 'muaf.broken', _kPre = 'muaf.pre';

  static bool muafDay(Map<String, PrayerStatus> day) =>
      day.values.where((s) => s == PrayerStatus.excused).length >= 2;

  static bool _isKm(PrayerStatus? s) => s == PrayerStatus.prayed || s == PrayerStatus.missed;

  /// Gün haftayı bozar mı: en az 2 vakit Kıldı / Kılmadı. [skip]: başlangıç gününde hafta başlamadan önce
  /// işaretlenmiş vakitler (sayılmaz).
  static bool muafBreaks(Map<String, PrayerStatus> day, {Set<String> skip = const {}}) =>
      prayerKeys.where((k) => !skip.contains(k) && _isKm(day[k])).length >= 2;

  /// Başlangıç gününde hafta başlarken zaten Kıldı / Kılmadı olan vakitler (virgülle; sunucuya da gider).
  static Set<String> _muafPre() =>
      (AppSettings.prefs.getString(_kPre) ?? '').split(',').where((k) => k.isNotEmpty).toSet();

  static DateTime? _muafDate(String key) => DateTime.tryParse(AppSettings.prefs.getString(key) ?? '');

  /// Telefonda kayıtlı başlangıç (hafta bozulmuş olsa da); [muafDays] gün dolduysa null.
  static DateTime? _muafStored(DateTime now) {
    final d = _muafDate(_kStart);
    return inMuafWeek(now, d) ? d : null;
  }

  /// [start] haftasının bozulduğu gün; bozulmadıysa null.
  static DateTime? _muafBrokenOn(DateTime? start) {
    final b = _muafDate(_kBroken);
    return b != null && inMuafWeek(b, start) ? b : null;
  }

  /// Süren Muaf haftasının başlangıcı (bu telefonda); yoksa, bittiyse ya da bozulduysa null.
  static DateTime? muafStart([DateTime? now]) {
    final d = _muafStored(now ?? DateTime.now());
    return _muafBrokenOn(d) == null ? d : null;
  }

  /// Telefonda kayıtlı hafta (süresi dolmuş ya da bozulmuş olsa da): başlangıç ve bu haftanın bozulduğu gün.
  /// Kaçırılan otomatik Muaf'lar için ([muafFillDays]).
  static ({DateTime? start, DateTime? broken}) muafRecord() {
    final start = _muafDate(_kStart);
    return (start: start, broken: _muafBrokenOn(start));
  }

  /// Otomatik Muaf yazılacak günler (saf kural): [now]'dan en çok 2 gün geriye (sunucunun kabul ettiği pencere),
  /// haftanın içindeki ve bozulduğu günden önceki günler. Hafta bitmiş olsa da kaçırılan günler doldurulur
  /// (uygulama günlerce açılmazsa "kılınmadı" sayılmasın); bugün yalnız hafta sürüyorsa.
  static List<DateTime> muafFillDays({required DateTime? start, required DateTime? broken, required DateTime now}) {
    if (start == null) return const [];
    final b = broken == null ? null : DateTime(broken.year, broken.month, broken.day);
    return [
      for (final back in const [2, 1, 0])
        if (Notifications.inMuafWeek(DateTime(now.year, now.month, now.day - back), start) &&
            (b == null || DateTime(now.year, now.month, now.day - back).isBefore(b)))
          DateTime(now.year, now.month, now.day - back),
    ];
  }

  /// Bugünün vakti girmemiş boş vakitleri Muaf olacak mı? (hafta sürüyor)
  static bool muafAhead() => muafStart() != null;

  /// Elle yapılan işaretten sonra Muaf haftasının yeni durumu (saf kural). [start]: kayıtlı başlangıç (bozulmuş
  /// olsa da), [broken]: bozulduğu gün. [before]/[after]: [day] gününün kullanıcı işaretleri (otomatik Muaf'lar
  /// hariç). Yalnız [today] tarihindeki işaret sayılır. [pre]: başlangıç gününde hafta başlamadan önce Kıldı /
  /// Kılmadı işaretlenmiş vakitler. [undo]: başlangıç gününde hafta geri alındı.
  static ({DateTime? start, DateTime? broken, bool undo, Set<String> pre}) muafAfterMark({
    required DateTime? start,
    required DateTime? broken,
    required Set<String> pre,
    required DateTime day,
    required DateTime today,
    required Map<String, PrayerStatus> before,
    required Map<String, PrayerStatus> after,
  }) {
    final same = (start: start, broken: broken, undo: false, pre: pre);
    final d = DateTime(day.year, day.month, day.day), t = DateTime(today.year, today.month, today.day);
    if (d != t) return same; // geçmiş gün haftayı etkilemez
    final live = start != null && broken == null;
    if (!live && !muafDay(before) && muafDay(after)) {
      // Hafta başlamadan önce konmuş Kıldı / Kılmadı'lar haftayı bozmaz: yalnız bundan sonra konanlar sayılır
      return (start: t, broken: null, undo: false, pre: {for (final k in prayerKeys) if (_isKm(after[k])) k});
    }
    if (start == null) return same;
    if (start == t && muafDay(before) && !muafDay(after)) {
      return (start: null, broken: null, undo: true, pre: const <String>{});
    }
    if (broken != null && broken != t) return same; // önceki gün bozuldu: kesinleşti
    // Hafta başladıktan sonra yeniden işaretlenen (değiştirilen ya da kaldırılan) vakit artık "önceden işaretli"
    // sayılmaz: işaretin konduğu ana bakılır
    final left = start == t ? {for (final k in pre) if (before[k] == after[k]) k} : pre;
    final skip = start == t ? left : const <String>{};
    return (start: start, broken: muafBreaks(after, skip: skip) ? t : null, undo: false, pre: left);
  }

  /// Telefonda kayıtlı ham durum (sunucuya bu gönderilir): başlangıç ve bozulma günü ('yyyy-AA-GG' ya da null),
  /// başlangıç gününde önceden işaretli vakitler (virgülle ya da null).
  static ({String? start, String? broken, String? pre}) muafState() => (
        start: AppSettings.prefs.getString(_kStart),
        broken: AppSettings.prefs.getString(_kBroken),
        pre: AppSettings.prefs.getString(_kPre),
      );

  /// Sunucudaki durumu telefona yazar (başka telefonda ya da çıkıştan önce başlayan / bozulan / geri alınan
  /// hafta). Dönüş: değişti mi.
  static Future<bool> applyServerState(String? start, String? broken, String? pre) async {
    final cur = muafState();
    if (cur.start == start && cur.broken == broken && cur.pre == pre) return false;
    final p = AppSettings.prefs;
    if (pre == null) {
      await p.remove(_kPre);
    } else {
      await p.setString(_kPre, pre);
    }
    if (start == null) {
      await p.remove(_kStart);
    } else {
      await p.setString(_kStart, start);
    }
    if (broken == null) {
      await p.remove(_kBroken);
    } else {
      await p.setString(_kBroken, broken);
    }
    if (cur.start != start) muafEpoch++;
    return true;
  }

  /// [muafAfterMark] sonucunu telefona yazar. Dönüş: durum değişti mi (hafta başladı / bozuldu / bozulması geri
  /// alındı / bitti ya da önceden işaretli vakit yeniden işaretlendi); geri alındıysa başlangıç günü.
  /// [brokeToday]: hafta bugün bozuldu (bugünün ilk Kıldı/Kılmadı'sından sonraki otomatik Muaf'lar Bekliyor'a döner);
  /// [unbrokeToday]: bugünkü bozulma aynı gün geri alındı (yalnız bozulmayla sıfırlananlar geri yazılır).
  static Future<({bool changed, String? undoFrom, bool brokeToday, bool unbrokeToday, bool pendingBreak})> onManualMark(
      DateTime day, Map<String, PrayerStatus> before, Map<String, PrayerStatus> after) async {
    final now = DateTime.now();
    final start = _muafStored(now), broken = _muafBrokenOn(start);
    final pre = start == null ? const <String>{} : _muafPre();
    final r = muafAfterMark(start: start, broken: broken, pre: pre, day: day, today: now, before: before, after: after);
    // Bozulma hemen yazılmaz (kullanıcı kararı, 12 Ara 2026): 1 dk sonra son işaretlere göre karar verilir
    // ([resolvePendingBreak]); Kıldı→Kılmadı→Muaf dokunurken hafta bir an bozulmasın. Bu sırada hafta sürüyor görünür.
    if (r.start != null && r.start == start && broken == null && r.broken != null) {
      final p = AppSettings.prefs;
      await p.setString(_kBreakPending, '${dateKey(r.broken!)}|${now.millisecondsSinceEpoch}');
      final preChanged = r.pre.length != pre.length;
      if (r.pre.isEmpty) {
        await p.remove(_kPre);
      } else {
        await p.setString(_kPre, r.pre.join(','));
      }
      return (changed: preChanged, undoFrom: null, brokeToday: false, unbrokeToday: false, pendingBreak: true);
    }
    if (r.start == start && r.broken == broken && r.pre.length == pre.length) {
      return (changed: false, undoFrom: null, brokeToday: false, unbrokeToday: false, pendingBreak: false);
    }
    final brokeToday = r.start != null && r.start == start && broken == null && r.broken != null;
    final unbrokeToday = r.start != null && r.start == start && broken != null && r.broken == null;
    if (r.start != start) muafEpoch++;
    final p = AppSettings.prefs;
    if (r.start == null) {
      await p.remove(_kStart);
    } else if (r.start != start) {
      await p.setString(_kStart, dateKey(r.start!));
    }
    if (r.broken == null) {
      await p.remove(_kBroken);
    } else {
      await p.setString(_kBroken, dateKey(r.broken!));
    }
    if (r.pre.isEmpty) {
      await p.remove(_kPre);
    } else {
      await p.setString(_kPre, r.pre.join(','));
    }
    return (
      changed: true,
      undoFrom: r.undo ? dateKey(start!) : null,
      brokeToday: brokeToday,
      unbrokeToday: unbrokeToday,
      pendingBreak: false
    );
  }

  /// Bekleyen bozulma kararı: 'yyyy-AA-GG|ms' (işaretin günü ve zamanı).
  static const _kBreakPending = 'muaf.breakPending';
  static const breakDelay = Duration(minutes: 1);

  /// Bekleyen bozulma varsa günü ve konduğu an.
  static ({DateTime day, DateTime at})? breakPending() {
    final v = AppSettings.prefs.getString(_kBreakPending);
    if (v == null) return null;
    final i = v.indexOf('|');
    final d = DateTime.tryParse(i < 0 ? v : v.substring(0, i));
    final ms = i < 0 ? null : int.tryParse(v.substring(i + 1));
    if (d == null) return null;
    return (day: d, at: DateTime.fromMillisecondsSinceEpoch(ms ?? 0));
  }

  /// Bekleyen bozulma hâlâ geçerli mi (saf kural): hafta sürüyor, gün haftanın içinde ve o günün kullanıcı
  /// işaretleri ([marks]) hâlâ en az 2 Kıldı / Kılmadı. Karar işaretin gününe göre verilir (gece yarısını geçse de).
  static bool pendingBreakHolds({
    required DateTime? start,
    required DateTime? broken,
    required Set<String> pre,
    required DateTime day,
    required Map<String, PrayerStatus> marks,
  }) {
    if (start == null || broken != null || !inMuafWeek(day, start)) return false;
    final d = DateTime(day.year, day.month, day.day), s0 = DateTime(start.year, start.month, start.day);
    return muafBreaks(marks, skip: d == s0 ? pre : const <String>{});
  }

  /// Bekleyen bozulmaya karar verir ve kaydı siler. [marks]: o günün kullanıcı işaretleri. Dönüş: hafta bozuldu mu.
  static Future<bool> resolvePendingBreak(DateTime day, Map<String, PrayerStatus> marks) async {
    await AppSettings.prefs.remove(_kBreakPending);
    final start = _muafDate(_kStart);
    if (!pendingBreakHolds(start: start, broken: _muafBrokenOn(start), pre: _muafPre(), day: day, marks: marks)) {
      return false;
    }
    await AppSettings.prefs.setString(_kBroken, dateKey(day));
    return true;
  }

  /// Bozulma gününde Bekliyor'a dönecek otomatik Muaf vakitleri (saf kural; kullanıcı kararı, 11 Ara 2026): o günün
  /// ilk Kıldı/Kılmadı vaktinden SONRAKİ, hâlâ Muaf olan otomatik vakitler. Öncekiler (Muaf'ken geçen) ve elle
  /// konan Muaf'lar kalır.
  static List<String> breakResetKeys(String date, Map<String, PrayerStatus> day, Set<String> auto) {
    final first = prayerKeys.indexWhere((k) => _isKm(day[k]));
    if (first < 0) return const [];
    return [
      for (final k in prayerKeys.skip(first + 1))
        if (day[k] == PrayerStatus.excused && auto.contains('$date|$k')) k,
    ];
  }

  /// Bozulmayla Bekliyor'a çevrilen vakitler ('tarih|vakit'): bozulma aynı gün geri alınırsa yalnız bunlar geri
  /// yazılır (kullanıcının elle Bekliyor yaptığı vakit yeniden yazılmaz). Yalnız bugünün kaydı geçerlidir.
  static const _kBreakReset = 'muaf.breakReset';
  static List<String> breakResetSlots(String date) => [
        for (final s in AppSettings.prefs.getStringList(_kBreakReset) ?? const <String>[])
          if (s.startsWith('$date|')) s,
      ];
  static Future<void> setBreakResetSlots(List<String> slots) async {
    if (slots.isEmpty) {
      await AppSettings.prefs.remove(_kBreakReset);
    } else {
      await AppSettings.prefs.setStringList(_kBreakReset, slots);
    }
  }

  /// Karne için kayıtlı Muaf haftasının geçmiş günlerindeki BOŞ vakitler Muaf (nötr) sayılır (saf kural; kullanıcı
  /// kararı, 11 Ara 2026): uygulama açılmayınca 2 günden eskiye yazılamayan vakitler "kılınmadı" sayılmasın.
  /// [autoMuafKeys] ile aynı kural: başlangıç gününde ilk Muaf'tan öncekiler dolmaz; bozulma günü ve sonrası, bugün
  /// ve sonrası dolmaz. Kopya döner; asıl veri (önbellek, sunucu) değişmez.
  static Map<String, Map<String, PrayerStatus>> muafFillForKarne(Map<String, Map<String, PrayerStatus>> data,
      {required DateTime? start, required DateTime? broken, required DateTime today}) {
    if (start == null) return data;
    final t0 = DateTime(today.year, today.month, today.day);
    final b = broken == null ? null : DateTime(broken.year, broken.month, broken.day);
    final out = Map.of(data);
    for (var i = 0; i < muafDaysFor(start); i++) {
      final d = DateTime(start.year, start.month, start.day + i);
      if (!d.isBefore(t0) || (b != null && !d.isBefore(b))) break;
      final k = dateKey(d);
      final day = data[k] ?? const <String, PrayerStatus>{};
      final keys = autoMuafKeys(day, startDay: i == 0, arrived: (_) => true);
      if (keys.isEmpty) continue;
      out[k] = {...day, for (final key in keys) key: PrayerStatus.excused};
    }
    return out;
  }

  /// Muaf haftası geri alınınca otomatik yazılmış bir vaktin akıbeti (saf kural). [from]'dan önceki günler
  /// (önceki hafta) kalır. Diğerleri sunucunun kabul ettiği günde ([writable]) hâlâ Muaf ise Bekliyor'a döner;
  /// değilse yalnız otomatik kaydı silinir.
  static MuafUndo muafUndoFor(String date,
      {required String from, required bool writable, required PrayerStatus? status}) {
    if (date.compareTo(from) < 0) return MuafUndo.skip;
    return writable && status == PrayerStatus.excused ? MuafUndo.reset : MuafUndo.unmark;
  }

  /// Muaf haftasında otomatik yazılan vakitler ('tarih|vakit'): elle işaret sayılmazlar.
  static Set<String> autoMuafSlots() => (AppSettings.prefs.getStringList(_kAuto) ?? const []).toSet();

  /// Otomatik yazılan vakti kaydeder ya da (kullanıcı o vakte dokununca) kayıttan siler; 9 günden eskiler budanır.
  static Future<void> markAutoMuaf(String date, String key, bool auto) async {
    final set = autoMuafSlots();
    final slot = '$date|$key';
    if (auto ? !set.add(slot) : !set.remove(slot)) return;
    final now = DateTime.now();
    final oldest = dateKey(DateTime(now.year, now.month, now.day - 9)); // eski kuralla (8 gün) başlamış haftaların kayıtları da kalsın
    set.removeWhere((s) => s.compareTo(oldest) < 0);
    await AppSettings.prefs.setStringList(_kAuto, set.toList()..sort());
  }

  /// Gün okuyucu: kullanıcının kendi işaretleri (otomatik yazılan Muaf'lar çıkarılır).
  static Map<String, PrayerStatus> Function(String date) manualDays(
      Map<String, PrayerStatus> Function(String date) dayOf, Set<String> auto) =>
      (date) => Map.of(dayOf(date))
        ..removeWhere((k, v) => v == PrayerStatus.excused && auto.contains('$date|$k'));

  /// Muaf haftasında [day] gününe yazılacak boş vakitler: vakti girmiş ([arrived]) boş vakitler;
  /// başlangıç gününde ([startDay]) ilk Muaf'tan öncekiler hariç (kılınmamış vakit gizlenmesin). Başlangıç gününde
  /// hiç Muaf kalmadıysa o güne yazılmaz (12 Ara 2026; sunucudaki gece işi de aynı, geçiş 80).
  static List<String> autoMuafKeys(Map<String, PrayerStatus> day,
      {required bool startDay, required bool Function(String key) arrived}) {
    final first = startDay ? prayerKeys.indexWhere((k) => day[k] == PrayerStatus.excused) + 1 : 0;
    if (startDay && first == 0) return const [];
    return [
      for (final k in prayerKeys.skip(first))
        if ((day[k] ?? PrayerStatus.none) == PrayerStatus.none && arrived(k)) k,
    ];
  }

  static String dateKey(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// [day] Muaf haftasında mı? (başlangıç günü dahil toplam [muafDaysFor] gün)
  static bool inMuafWeek(DateTime day, DateTime? start) {
    if (start == null) return false;
    final n = DateTime.utc(day.year, day.month, day.day).difference(DateTime.utc(start.year, start.month, start.day)).inDays;
    return n >= 0 && n < muafDaysFor(start);
  }

  /// Vakit işaretlenince (Kıldı / Kılmadı / Muaf) o günün "kıldın mı?" bildirimi iptal edilir.
  static Future<void> cancelFollowUp(DateTime day, String prayerKey) async {
    final i = prayerKeys.indexOf(prayerKey);
    if (i < 0) return;
    try {
      await init();
      await _plugin.cancel(id: followUpId(day, i));
    } catch (e) {
      Log.warn('kıldın mı iptali', e);
    }
  }

  static Future<void>? _running;
  static Timer? _soon;

  /// Vakit işaretlenince kısa gecikmeyle (peş peşe dokunuşlarda tek sefer) yeniden kurar:
  /// "Bekliyor"a geri alınan vaktin "kıldın mı?" bildirimi ve kurulum sırasında yapılan işaret için.
  static void rescheduleSoon() {
    _soon?.cancel();
    _soon = Timer(const Duration(seconds: 5), () => unawaited(reschedule()));
  }

  /// Önümüzdeki 10 günün hatırlatmalarını yeniden kurar. Aynı anda iki kez çalışmaz (çağrılar sıraya girer).
  static Future<void> reschedule() async {
    final prev = _running;
    final done = () async {
      if (prev != null) {
        try {
          await prev;
        } catch (_) {}
      }
      await _rescheduleNow();
    }();
    _running = done;
    try {
      await done;
    } finally {
      if (identical(_running, done)) _running = null;
    }
  }

  /// Önce yeni plan eksiksiz hazırlanır; hazırlanırken hata olursa (vakit servisi, bozuk önbellek)
  /// mevcut hatırlatmalara DOKUNULMAZ. Plan hazırsa yalnızca bu sınıfın kimlikleri iptal edilip yenileri kurulur.
  static Future<void> _rescheduleNow() async {
    final plan = <(int, String, String, DateTime, AndroidNotificationDetails)>[];
    if (Pro.isDemo) {
      // demo: vakit/mübarek gün hatırlatmaları kurulmaz; eskiden kalan varsa kaldırılır
      await _apply(plan);
      return;
    }
    try {
      await init();
      final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
      _exact = await android?.canScheduleExactNotifications() ?? false;
      // Önce 30 günlük Diyanet vaktini önbelleğe al (internet yoksa hızlıca geçer)
      try {
        await PrayerTimesService.prefetch30().timeout(const Duration(seconds: 20));
      } catch (e) {
        Log.warn('vakit', e);
      }
      final now = DateTime.now();
      final lead = AppSettings.reminderMinutes;
      // Muaf haftası: namaz hatırlatmaları kurulmaz. Yalnız cinsiyeti kadın olarak kayıtlı kişide sayılır
      // (hafta sürerken erkeğe çevrildiyse ya da cinsiyet seçilmediyse sayılmaz; tahmin yapılmaz).
      final muafFrom = AppSettings.isFemale ? muafStart(now) : null;
      var id = 1;
      // 10 gün ileri: uygulama 10 gün açılmasa da hatırlatmalar sürer (≈70 alarm; Android sınırı 500)
      for (var d = 0; d < 10; d++) {
        final day = DateTime(now.year, now.month, now.day).add(Duration(days: d));
        if (AppSettings.prayerReminders) {
          final pt = await PrayerTimesService.forDate(day);
          final friday = day.weekday == DateTime.friday && !AppSettings.isFemale; // Cuma kadına farz değil: normal Öğle
          final list = [
            (prayerLabels['fajr']!, 'fajr', pt.imsak),
            (friday ? t('Cuma Namazı', 'Friday Prayer') : prayerLabels['dhuhr']!, friday ? 'cuma' : 'dhuhr', pt.ogle),
            (prayerLabels['asr']!, 'asr', pt.ikindi),
            (prayerLabels['maghrib']!, 'maghrib', pt.aksam),
            (prayerLabels['isha']!, 'isha', pt.yatsi),
          ];
          final marks = d == 0 ? LocalStore.day(todayStr()) : const <String, PrayerStatus>{};
          final quiet = inMuafWeek(day, muafFrom);
          for (final (i, (name, key, hhmm)) in list.indexed) {
            final at = pt.at(hhmm).subtract(Duration(minutes: lead));
            if (at.isAfter(now) && !quiet) {
              // Vakte özel hadis / ayet / dua (gün gün döner)
              final quotes = approachingQuotes[key] ?? _pool;
              final q = quotes[(_dayOfYear(day) + day.year) % quotes.length];
              final cuma = key == 'cuma';
              final title = cuma
                  ? t('🕌 Hayırlı Cumalar! Cuma Namazına $lead Dakika Kaldı ($hhmm)',
                      '🕌 Jumuah Mubarak! $lead Minutes to Friday Prayer ($hhmm)')
                  : t('🕌 $name Vaktine $lead Dakika Kaldı ($hhmm)', '🕌 $lead Minutes to $name ($hhmm)');
              final lead2 = cuma
                  ? t('Abdestini tazeleyip Cuma namazı ve hutbeye yetişmek için camiye hazırlanmayı unutma. 🤲',
                      "Don't forget to renew your wudu and get ready to reach the mosque for the Friday prayer and khutbah. 🤲")
                  : t('Haydi namaza 🤲', 'Come to prayer 🤲');
              plan.add((id, title, '$lead2\n\n${q.title}: ${q.text}\n— ${q.source}', at, _prayerChannel));
            }
            // Vakit girişinden 33 dk sonra: bugün zaten işaretliyse (Kıldı / Kılmadı / Muaf) kurulmaz
            final followAt = pt.at(hhmm).add(const Duration(minutes: followUpMinutes));
            final done = (marks[prayerKeys[i]] ?? PrayerStatus.none) != PrayerStatus.none;
            if (followAt.isAfter(now) && !done && !quiet) {
              plan.add((
                followUpId(day, i),
                t('🤲 $name namazını kıldın mı?', '🤲 Have you prayed $name?'),
                followUpBody(guest: isGuest),
                followAt,
                _prayerChannel,
              ));
            }
            id++;
          }
        }
      }
      // Mübarek günler: 1 gün kala akşam 19:00'da açıklamalı hatırlatma (önümüzdeki 60 gün)
      try {
        await DiniGunler.ensure().timeout(const Duration(seconds: 30));
      } catch (e) {
        Log.warn('mübarek günler', e); // eldeki liste ile devam
      }
      var did = 300;
      for (final e in DiniGunler.events) {
        final at = DateTime(e.date.year, e.date.month, e.date.day, 19).subtract(const Duration(days: 1));
        if (!at.isAfter(now) || at.difference(now).inDays > 60) continue;
        final g = e.gun;
        final when = g.eveBefore ? t('Yarın akşam', 'Tomorrow evening') : t('Yarın', 'Tomorrow');
        final title = g.bayram
            ? t('${g.emoji} $when ${g.name} · Bayramınız mübarek olsun!', '${g.emoji} $when: ${g.name} · Eid Mubarak!')
            : t('${g.emoji} $when ${g.name}', '${g.emoji} $when: ${g.name}');
        plan.add((did++, title, g.meaning, at, _contentChannel));
      }
    } catch (e) {
      // Plan hazırlanamadı: kurulu hatırlatmalar yerinde kalır, bir sonraki açılışta yeniden denenir
      Log.warn('hatırlatma planı', e);
      return;
    }
    await _apply(plan);
  }

  /// Planı uygular: önce yeniler kurulur (aynı kimlik eskisinin üzerine yazar), sonra planda olmayan
  /// eski hatırlatmalar iptal edilir. Böylece kurma yarıda kesilse bile telefon hatırlatmasız kalmaz.
  static Future<void> _apply(List<(int, String, String, DateTime, AndroidNotificationDetails)> plan) async {
    try {
      for (final (id, title, text, at, channel) in plan) {
        await _schedule(id, title, text, at, channel);
      }
    } catch (e) {
      // Bildirim izni yoksa vb.: eskiler yerinde kalır
      Log.warn('hatırlatma kurma', e);
      return;
    }
    try {
      final keep = {for (final p in plan) p.$1};
      final pending = await _plugin.pendingNotificationRequests();
      for (final r in pending) {
        if (isManagedId(r.id) && !keep.contains(r.id)) await _plugin.cancel(id: r.id);
      }
    } catch (e) {
      Log.warn('eski hatırlatma temizliği', e);
    }
  }

  static final _pool = [...hadisler, ...dualar, ...ozluSozler];
  static int _dayOfYear(DateTime d) => d.difference(DateTime(d.year, 1, 1)).inDays + 1;

  static Future<void> _schedule(int id, String title, String body, DateTime at,
      AndroidNotificationDetails channel) {
    // Uzun metin bildirimde açılınca tamamı görünsün
    final details = AndroidNotificationDetails(
      channel.channelId,
      channel.channelName,
      channelDescription: channel.channelDescription,
      importance: channel.importance,
      priority: channel.priority,
      styleInformation: BigTextStyleInformation(body, contentTitle: title),
    );
    return _plugin.zonedSchedule(
      id: id,
      title: title,
      body: body,
      scheduledDate: tz.TZDateTime.from(at, tz.local),
      notificationDetails: NotificationDetails(android: details),
      // Tam zamanında: izin varsa kesin alarm, yoksa Android'in esnek zamanlaması
      androidScheduleMode: _exact ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle,
    );
  }
}
