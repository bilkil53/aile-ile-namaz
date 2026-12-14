import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'log.dart';
import 'models.dart';
import 'sync_logic.dart';
import 'settings.dart';

/// Kayıtlar:
/// - Giriş yapmadan gezinenler (misafir): kayıt yapılmaz (gezinti yalnızca bakmak içindir);
///   giriş yapınca gezintiden hiçbir şey aktarılmaz.
/// - Giriş yapanlar için son bilinen durum (çevrimdışı gösterim) telefonda.
/// - İnternet yokken yapılan işlemlerin bekleme kuyruğu telefonda.
class LocalStore {
  static String _pk(String date) => 'lp_$date';

  /// Giriş yoksa kalıcı kayıt yapılmaz.
  static bool get _mem {
    try {
      return Supabase.instance.client.auth.currentUser == null;
    } catch (_) {
      return true; // istemci hazır değil: kalıcı yazma yapma (misafir gibi davran)
    }
  }

  // ---- Misafir (gezinti) modu: yalnızca bakmak için; her açılışta Hoş Geldiniz penceresi gelir ----
  static bool _guestMode = false;
  static bool get guestMode => _guestMode;
  static final guestChanged = ValueNotifier<int>(0);
  static Future<void> setGuestMode(bool v) async {
    _guestMode = v;
    clearGuest();
    guestChanged.value++;
  }

  // Gezinti modu yalnızca bakmak içindir: kayıt yapılmaz, giriş sonrası hiçbir şey hesaba aktarılmaz.
  // Bu bellek alanları yalnızca giriş yokken okumaların boş dönmesi içindir.
  static final Map<String, Map<String, PrayerStatus>> _gDays = {};
  static final Map<String, (int, int)> _gKaza = {};

  static void clearGuest() {
    _gDays.clear();
    _gKaza.clear();
  }

  // ---- Hesap ayrımı: telefondaki kişisel veriler tek hesaba aittir ----
  static const _kOwner = 'store.owner';

  /// Bir hesaba ait telefondaki kişisel veriler mi? (Ayarlar ve vakit önbelleği cihaza aittir, silinmez.)
  static bool isUserKey(String k) =>
      k.startsWith('lp_') ||
      k.startsWith('pro.') ||
      k.startsWith('cuma.') ||
      k.startsWith('karne.') ||
      k.startsWith('muaf.') ||
      k.startsWith('sync.') ||
      const {'lk', 'queue', 'myName', 'familySnapshot', 'childWeek'}.contains(k);

  /// Telefondaki kişisel verileri (bekleyen kuyruk, gün/kaza önbelleği, ad, aile görünümü) bu hesaba
  /// bağlar. Başka bir hesabın verisi varsa önce silinir: bir hesabın bekleyen kaydı başka hesaba
  /// yazılamaz, verisi başka hesapta görünmez. Dönüş: önceki hesabın verisi silindi mi.
  /// (Eski sürümden gelen sahipsiz veri bu hesabındır sayılır: güncellemede bekleyen kayıt kaybolmaz.)
  /// Telefondaki kişisel verinin bağlı olduğu hesap (yoksa null).
  static String? get owner => AppSettings.prefs.getString(_kOwner);

  static bool bindUser(String uid) {
    final p = AppSettings.prefs;
    final owner = p.getString(_kOwner);
    if (owner == uid) {
      // Aynı hesap: bellekte/diskte bu hesap adına saklanmış kayıt kaldıysa (ör. saklama diske
      // yazılamadı) kuyruğa geri alınır; telefondaki daha yeni kayıt önce gelir.
      if (parkedCount(uid) > 0) restoreParked(uid);
      restoreMuaf(uid);
      return false;
    }
    if (owner != null) {
      // Önceki hesabın gönderilmemiş kayıtları silinmez: o hesap adına saklanır (bu hesap göremez,
      // onun adına gönderemez); önceki hesap bu telefonda tekrar girince geri yüklenir.
      // Saklama bellekte hemen olur (silmeden önce); diske yazılamazsa uyarı bırakılır, bellekteki
      // kopya bu açılış boyunca durur ve sonraki yazmada diske geçer.
      parkMuaf(owner);
      unawaited(parkPending(owner).then((ok) {
        if (!ok) Log.warn('hesap', 'önceki hesabın bekleyen kayıtları diske yazılamadı');
      }));
      wipeUserData();
    }
    unawaited(p.setString(_kOwner, uid));
    final back = restoreParked(uid);
    restoreMuaf(uid);
    if (back > 0) Log.warn('hesap', 'saklanan $back gönderilmemiş kayıt geri yüklendi');
    return owner != null;
  }

  // ---- Saklanan (park edilmiş) gönderilmemiş kayıtlar: hesap başına, en fazla 30 gün ----
  static const _kParked = 'parked.v1';
  static const parkDays = 30;

  /// Kaza kaydı mutlak sayı taşır: başka telefonda yapılmış yeni bir değişikliği ezmesin diye kısa tutulur.
  static const parkKazaDays = 3;

  static Map<String, dynamic> _parked() {
    try {
      final raw = AppSettings.prefs.getString(_kParked);
      return raw == null ? {} : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  /// Saklanan kayıtları diske yazar. Bellekteki kopya çağrı anında güncellenir (sonraki okumalar
  /// hemen görür); dönüş diske yazılıp yazılmadığıdır.
  static Future<bool> _saveParked(Map<String, dynamic> m) async {
    final p = AppSettings.prefs;
    try {
      return m.isEmpty ? await p.remove(_kParked) : await p.setString(_kParked, jsonEncode(m));
    } catch (_) {
      return false;
    }
  }

  /// Bu hesabın gönderilmemiş kayıtlarını telefonda ayrı saklar (çıkışta / hesap değişiminde).
  /// Dönüş: diske yazıldı mı (saklanacak kayıt yoksa true). Yazılamazsa bir kez daha denenir.
  static Future<bool> parkPending(String uid, {DateTime? now}) async {
    final q = queue();
    if (q.isEmpty || uid.isEmpty || uid == 'local') return true;
    final m = _parked();
    final old = (m[uid] as Map?)?['queue'] as List? ?? const [];
    final at = (now ?? DateTime.now()).toUtc().toIso8601String();
    // Aynı vakit/kaza için en yeni kayıt kalır. Saklama zamanı kayıt başına tutulur ('pa'):
    // yeni bir saklama eski kayıtların süresini uzatmaz.
    final merged = <Map<String, dynamic>>[
      for (final o in old.cast<Map>()) Map<String, dynamic>.from(o),
    ];
    for (final o in q) {
      merged.removeWhere((x) => _sameTarget(x, o));
      merged.add({...o, 'pa': at});
    }
    m[uid] = {'queue': merged};
    // İlk yazma çağrısı beklemeden önce yapılır: bellekteki kopya silme işleminden önce hazırdır
    if (await _saveParked(m)) return true;
    return _saveParked(m);
  }

  static bool _sameTarget(Map<String, dynamic> a, Map<String, dynamic> b) =>
      a['t'] == b['t'] &&
      ((a['t'] == 'prayer' && a['date'] == b['date'] && a['key'] == b['key']) ||
          (a['t'] == 'kaza' && a['type'] == b['type']));

  /// Bu hesap için saklanan kayıtları kuyruğa geri koyar (30 günden eskiler atılır). Dönüş: kaç kayıt.
  static bool _expired(Map o, DateTime t) {
    final at = DateTime.tryParse((o['pa'] as String?) ?? '');
    if (at == null) return true;
    final days = o['t'] == 'kaza' ? parkKazaDays : parkDays;
    return t.difference(at).inDays >= days;
  }

  static int restoreParked(String uid, {DateTime? now}) {
    final m = _parked();
    final t = now ?? DateTime.now();
    // Süresi dolanlar (bütün hesaplarda) atılır
    for (final k in m.keys.toList()) {
      final list = ((m[k] as Map?)?['queue'] as List? ?? const []).cast<Map>().where((o) => !_expired(o, t)).toList();
      if (list.isEmpty) {
        m.remove(k);
      } else {
        m[k] = {'queue': list};
      }
    }
    final entry = m.remove(uid) as Map?;
    unawaited(_saveParked(m));
    final items = (entry?['queue'] as List?)?.cast<Map>() ?? const [];
    if (items.isEmpty) return 0;
    final q = queue();
    var added = 0;
    for (final o in items) {
      final op = Map<String, dynamic>.from(o)
        ..remove('a')
        ..remove('pa');
      if (q.any((x) => _sameTarget(x, op))) continue; // telefondaki daha yeni kayıt kalır
      q.add(op);
      added++;
    }
    // Giriş kapısının çizimi sırasında çağrılır: bildirim çizim bitince yapılır
    unawaited(AppSettings.prefs.setString('queue', jsonEncode(q)));
    scheduleMicrotask(() => queueChanged.value++);
    return added;
  }

  /// Hesap silinince o hesabın saklanan kayıtları da silinir.
  static void dropParked(String uid) {
    final m = _parked();
    if (m.remove(uid) != null) unawaited(_saveParked(m));
    final mm = _parkedMuaf();
    if (mm.remove(uid) != null) unawaited(_saveParkedMuaf(mm));
  }

  // ---- Saklanan Muaf haftası durumu (telefondaki 'muaf.*'): hesap başına, en fazla [parkDays] gün ----
  // Çıkışta / hesap değişiminde silinmeden önce saklanır, aynı hesap girince geri yüklenir: hangi Muaf'ın
  // otomatik yazıldığı ve gönderilemeyen (çevrimdışı) hafta durumu kaybolmasın (denetim 9 Ara 2026, bulgu 3-4).
  // Gönderilmemişse ('muaf.dirty') telefon kazanır ve gönderilir; değilse sunucudaki durum okunur.
  // Telefon değişir ya da sıfırlanırsa saklanan durum yoktur (sunucudaki son durum geçerli).
  static const _kParkedMuaf = 'parkedMuaf.v1';

  static Map<String, dynamic> _parkedMuaf() {
    try {
      final raw = AppSettings.prefs.getString(_kParkedMuaf);
      return raw == null ? {} : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    } catch (_) {
      return {};
    }
  }

  static Future<bool> _saveParkedMuaf(Map<String, dynamic> m) async {
    final p = AppSettings.prefs;
    try {
      return m.isEmpty ? await p.remove(_kParkedMuaf) : await p.setString(_kParkedMuaf, jsonEncode(m));
    } catch (_) {
      return false;
    }
  }

  /// Bu hesabın telefondaki Muaf haftası durumunu ayrı saklar (silmeden önce çağrılır).
  static void parkMuaf(String uid, {DateTime? now}) {
    if (uid.isEmpty || uid == 'local') return;
    final p = AppSettings.prefs;
    final keys = p.getKeys().where((k) => k.startsWith('muaf.')).toList();
    final m = _parkedMuaf();
    if (keys.isEmpty) {
      if (m.remove(uid) != null) unawaited(_saveParkedMuaf(m));
      return;
    }
    m[uid] = {
      'pa': (now ?? DateTime.now()).toUtc().toIso8601String(),
      'v': {for (final k in keys) k: p.get(k)},
    };
    unawaited(_saveParkedMuaf(m));
  }

  /// Bu hesap için saklanan Muaf haftası durumunu geri yükler (telefonda zaten durum varsa dokunmaz).
  /// Dönüş: geri yüklendi mi.
  static bool restoreMuaf(String uid, {DateTime? now}) {
    final m = _parkedMuaf();
    final entry = m.remove(uid) as Map?;
    if (entry == null) return false;
    unawaited(_saveParkedMuaf(m));
    final at = DateTime.tryParse((entry['pa'] as String?) ?? '');
    if (at == null || (now ?? DateTime.now()).difference(at).inDays >= muafKeepDays) return false; // özel nitelikli: kısa
    final p = AppSettings.prefs;
    if (p.getKeys().any((k) => k.startsWith('muaf.'))) return false;
    final v = Map<String, dynamic>.from((entry['v'] as Map?) ?? const {});
    for (final e in v.entries) {
      final x = e.value;
      if (x is String) {
        unawaited(p.setString(e.key, x));
      } else if (x is bool) {
        unawaited(p.setBool(e.key, x));
      } else if (x is List) {
        unawaited(p.setStringList(e.key, x.map((y) => '$y').toList()));
      }
    }
    return v.isNotEmpty;
  }

  static int parkedCount(String uid) => (((_parked()[uid] as Map?)?['queue'] as List?) ?? const []).length;

  /// Bütün hesaplar için saklanan gönderilmemiş kayıt sayısı (uygulama kaldırılırsa kaybolur).
  static int get parkedTotal => _parked().keys.fold(0, (n, k) => n + parkedCount(k));

  /// Hesaba ait telefondaki bütün kişisel verileri siler (çıkışta, hesap silmede, hesap değişince).
  /// Bellekteki önbellek hemen güncellenir; diske yazma arka planda tamamlanır.
  /// [keepQueue]: bekleyen kayıtlar ayrı saklanamadıysa kuyruk ve sahibi silinmez (fail-closed):
  /// aynı hesap girince kaldığı yerden gönderilir; başka hesap girerse önce yeniden saklanır.
  static void wipeUserData({bool keepQueue = false}) {
    final p = AppSettings.prefs;
    for (final k in p.getKeys().where(isUserKey).where((k) => !(keepQueue && k == 'queue')).toList()) {
      unawaited(p.remove(k));
    }
    if (!keepQueue) unawaited(p.remove(_kOwner));
    clearGuest();
    // Ekran çizimi sırasında çağrılabilir (giriş kapısı): bildirim çizim bitince yapılır
    scheduleMicrotask(() => queueChanged.value++);
  }

  /// Eski sürümlerin kalıcı misafir bayraklarını ve test dönemi önbelleğini bir kez temizle.
  /// (Test sürümlerinde telefona yazılmış işaretler ve bekleyen kuyruk tekrar buluta gitmesin.)
  static Future<void> cleanupLegacy() async {
    final p = AppSettings.prefs;
    await p.remove('guestMode');
    await p.remove('guestData');
    await p.remove('guestMergeId'); // önceki sürüm kimliği telefona yazıyordu
    if ((p.getInt('dataReset') ?? 0) < 1) {
      for (final k in p.getKeys().where((k) => k.startsWith('lp_')).toList()) {
        await p.remove(k);
      }
      await p.remove('lk');
      await p.remove('queue');
      await p.setInt('dataReset', 1);
    }
  }

  // ---- Günlük namaz ----
  static Map<String, PrayerStatus> day(String date) {
    if (_mem) return Map.of(_gDays[date] ?? const {});
    final raw = AppSettings.prefs.getString(_pk(date));
    if (raw == null) return {};
    final m = jsonDecode(raw) as Map<String, dynamic>;
    return {for (final e in m.entries) e.key: PrayerStatusX.parse(e.value as String?)};
  }

  static Future<void> saveDay(String date, Map<String, PrayerStatus> m) async {
    if (_mem) {
      _gDays[date] = Map.of(m);
      return;
    }
    await AppSettings.prefs.setString(_pk(date), jsonEncode({for (final e in m.entries) e.key: e.value.code}));
  }

  static Future<void> setPrayer(String date, String key, PrayerStatus s) async {
    final m = day(date);
    m[key] = s;
    await saveDay(date, m);
  }

  // ---- Kaza ----
  static Map<String, (int, int)> kaza() {
    if (_mem) return Map.of(_gKaza);
    final raw = AppSettings.prefs.getString('lk');
    if (raw == null) return {};
    final m = jsonDecode(raw) as Map<String, dynamic>;
    return {
      for (final e in m.entries)
        e.key: (((e.value as List)[0] as num).toInt(), ((e.value as List)[1] as num).toInt()),
    };
  }

  static Future<void> saveKaza(String type, int owed, int done) async {
    if (_mem) {
      _gKaza[type] = (owed, done);
      return;
    }
    final m = kaza();
    m[type] = (owed, done);
    await AppSettings.prefs.setString('lk', jsonEncode({for (final e in m.entries) e.key: [e.value.$1, e.value.$2]}));
  }

  // ---- Bekleme kuyruğu (çevrimdışı) ----
  static List<Map<String, dynamic>> queue() {
    final raw = AppSettings.prefs.getString('queue');
    if (raw == null) return [];
    return (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
  }

  /// Bekleyen kayıtlar değişince artar (vakit ve kaza satırlarındaki telefon / bulut işareti sessizce güncellensin).
  static final queueChanged = ValueNotifier<int>(0);

  static Future<void> saveQueue(List<Map<String, dynamic>> q) async {
    final w = AppSettings.prefs.setString('queue', jsonEncode(q));
    queueChanged.value++;
    await w;
  }

  /// Bu vaktin işareti henüz buluta gönderilmedi mi (telefonda bekliyor mu)?
  static bool isPrayerPending(String date, String key) =>
      queue().any((o) => o['t'] == 'prayer' && o['date'] == date && o['key'] == key);

  /// Bu kaza türünün son değişikliği henüz buluta gönderilmedi mi (Kaza ekranındaki telefon / bulut işareti)?
  static bool isKazaPending(String type) => queue().any((o) => o['t'] == 'kaza' && o['type'] == type);

  static Future<void> enqueue(Map<String, dynamic> op) async {
    final q = queue();
    // Aynı vakit/kaza için eski kaydı en yenisiyle değiştir
    q.removeWhere((o) =>
        o['t'] == op['t'] &&
        ((op['t'] == 'prayer' && o['date'] == op['date'] && o['key'] == op['key']) ||
            (op['t'] == 'kaza' && o['type'] == op['type'])));
    q.add(op);
    await saveQueue(q);
  }

  static int get pendingCount => queue().length;

  /// Kuyrukta bekleyen işlem sayısı türe göre: 'prayer' (namaz işareti) ya da 'kaza'.
  static int pendingOf(String type) => queue().where((o) => o['t'] == type).length;

  /// Bu türden bir kaydın buluta en son başarıyla yazıldığı an (eskiden Ayarlar'daki "Verilerin" kutusu; 13 Ara 2026'da kaldırıldı, değer yazılmaya devam eder).
  static Future<void> markSynced(String type) async {
    await AppSettings.prefs.setInt('sync.$type', DateTime.now().millisecondsSinceEpoch);
    queueChanged.value++; // açık olan Ayarlar ekranı saati hemen güncellesin
  }

  static DateTime? lastSynced(String type) {
    final ms = AppSettings.prefs.getInt('sync.$type') ?? 0;
    return ms > 0 ? DateTime.fromMillisecondsSinceEpoch(ms) : null;
  }

  /// Kuyruğu telefondan yeniden okuyup yalnızca bu işlemi siler. (Elde tutulan eski bir kopyayı
  /// geri yazmak, gönderim sürerken eklenen yeni işaretleri silerdi.)
  static Future<void> removeOp(Map<String, dynamic> op) async {
    final q = queue();
    final i = q.indexWhere((o) => sameQueueOp(o, op));
    if (i < 0) return;
    q.removeAt(i);
    await saveQueue(q);
  }

  /// Kuyruktaki bu işlemin bir alanını günceller (yeniden okuyarak). Dönüş: işlem hâlâ kuyrukta mı.
  static Future<bool> updateOp(Map<String, dynamic> op, String field, Object value) async {
    final q = queue();
    final i = q.indexWhere((o) => sameQueueOp(o, op));
    if (i < 0) return false;
    q[i][field] = value;
    await saveQueue(q);
    return true;
  }
}
