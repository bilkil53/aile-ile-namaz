import 'dart:async' show unawaited;
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;
import 'package:package_info_plus/package_info_plus.dart';

import '../data.dart';
import '../lang.dart';
import '../dini_gunler.dart';
import '../pro.dart';
import '../karne_badges.dart';
import '../karne_stars.dart';
import '../member_icon.dart';
import '../prayer_times.dart';
import '../notifications.dart';
import '../settings.dart';
import '../models.dart';
import '../theme.dart';
import '../widgets/prayer_icon.dart';

/// İbadet Karnesi: kişinin KENDİ gelişimi, okul karnesi mantığıyla. Tek aile bilgisi: ebeveynde (reis / eşi)
/// 15 yaş altı çocukların haftalık yıldız kartı (yalnız toplam; bildirim yok).
/// Dönem seçimi → genel not → vakit vakit karne (en çok aksatılan vakit) → aylık takvim
/// → kaza ilerlemesi → kişisel rozetler.
class KarneScreen extends StatefulWidget {
  const KarneScreen({super.key});

  @override
  State<KarneScreen> createState() => _KarneScreenState();
}

enum _Period { week, month, quarter }

class _KarneScreenState extends State<KarneScreen> with WidgetsBindingObserver {
  Map<String, Map<String, PrayerStatus>> _data = {};

  /// Karne hesabının okuduğu veri: kayıtlı Muaf haftasının geçmiş günlerindeki boş vakitler nötr (Muaf) sayılır
  /// (kopya; önbelleğe ve sunucuya yazılmaz). Puan, rozet ve takvim aynı haritayı okur.
  Map<String, Map<String, PrayerStatus>> get _view {
    final rec = Notifications.muafRecord();
    return Notifications.muafFillForKarne(_data, start: rec.start, broken: rec.broken, today: DateTime.now());
  }
  Map<String, (int, int)> _kaza = {};
  String _name = '';
  String _version = '';
  bool _loading = true;
  // Sunucuya ulaşılamadı: telefondaki son veri gösterilir; [_cachedAt] o verinin alındığı an
  bool _offline = false;
  DateTime? _cachedAt;
  _Period _period = _Period.week;

  /// Ebeveyn kartı: {week, pool, kids: [{id, label, icon, stars, full, goal, given}]}. Telefonda saklanır
  /// (çevrimdışı açılışta görünür); hafta değişince eski kart gösterilmez.
  Map<String, dynamic>? _kids;
  bool _kidBusy = false;

  void _proRebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    Pro.changed.removeListener(_proRebuild);
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    Pro.changed.addListener(_proRebuild);
    WidgetsBinding.instance.addObserver(this);
    PackageInfo.fromPlatform().then((i) {
      if (mounted) setState(() => _version = i.version);
    });
    _load();
    _loadKids();
  }

  // Son başarılı Karne verisi telefonda (çıkışta silinir: LocalStore 'karne.' anahtarları)
  static const _cacheKey = 'karne.cache';

  void _readCache() {
    try {
      final raw = AppSettings.prefs.getString(_cacheKey);
      if (raw == null) return;
      final j = jsonDecode(raw) as Map<String, dynamic>;
      _data = {
        for (final e in (j['d'] as Map<String, dynamic>).entries)
          e.key: {for (final p in (e.value as Map<String, dynamic>).entries) p.key: PrayerStatusX.parse(p.value as String?)},
      };
      _kaza = {
        for (final e in (j['k'] as Map<String, dynamic>).entries)
          e.key: ((e.value as List)[0] as int, (e.value as List)[1] as int),
      };
      _name = j['n'] as String? ?? '';
      final at = j['t'] as int?;
      _cachedAt = at == null ? null : DateTime.fromMillisecondsSinceEpoch(at);
    } catch (_) {
      // bozuk kayıt: sunucudan gelince üzerine yazılır
    }
  }

  void _writeCache() {
    unawaited(AppSettings.prefs.setString(
        _cacheKey,
        jsonEncode({
          'd': {
            for (final e in _data.entries) e.key: {for (final p in e.value.entries) p.key: p.value.code},
          },
          'k': {for (final e in _kaza.entries) e.key: [e.value.$1, e.value.$2]},
          'n': _name,
          't': DateTime.now().millisecondsSinceEpoch,
        })));
  }

  Future<void> _load() async {
    var loaded = false;
    if (!isGuest) {
      _readCache();
      if (_data.isNotEmpty) _loading = false; // initState içinde: ilk çizimden önce, setState gerekmez
    }
    try {
      // İlk hata beklemeden düşer: internet yoksa bant hemen çıkar (diğer sorgular bitmeyi beklemez)
      final r = await Future.wait<dynamic>([
        Repo.myAll(),
        Repo.myKaza(),
        Repo.myDisplayName(),
      ], eagerError: true);
      if (!mounted) return;
      setState(() {
        _data = r[0] as Map<String, Map<String, PrayerStatus>>;
        _kaza = r[1] as Map<String, (int, int)>;
        _name = r[2] as String;
        _offline = false;
      });
      loaded = true;
      if (!isGuest) _writeCache();
    } catch (_) {
      // çevrimdışı: eldeki veriyle göster, bant son güncelleme zamanını söyler
      if (mounted && !isGuest) setState(() => _offline = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
    // Dini günler (mevsimlik rozetler) ekranı bekletmez; gelince rozetler yenilenir
    await DiniGunler.ensure();
    if (!mounted) return;
    setState(() {});
    // Kayıtlar gelmediyse rozetler boş veriyle hesaplanır; bu durumda kazanılanlar kaydedilmez
    if (loaded) _announceNewBadges();
  }

  static const _kidKey = 'childWeek';

  /// Sekme açık tutulur (IndexedStack): uygulamaya dönünce ebeveyn kartı yeni haftaya geçebilsin.
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) unawaited(_loadKids());
  }

  /// Ebeveyn kartının verisi: önce telefondaki kayıt, sonra sunucu (yalnız haftalık toplam).
  /// Kart pazar yatsıdan 1 saat sonra biten haftayla yenilenir (bkz. [childCardWeek]).
  Future<void> _loadKids() async {
    if (isGuest || Pro.isDemo) return;
    final now = DateTime.now();
    var isha = const Duration(hours: 21); // vakit okunamazsa
    try {
      final y = (await PrayerTimesService.forDate(lastSunday(now))).yatsi.split(':');
      isha = Duration(hours: int.parse(y[0]), minutes: int.parse(y[1]));
    } catch (_) {}
    final week = childCardWeek(now, isha);
    final wk = _k(week);
    try {
      final c = jsonDecode(AppSettings.prefs.getString(_kidKey) ?? '{}') as Map<String, dynamic>;
      if (mounted) setState(() => _kids = c['week'] == wk ? c : null);
    } catch (_) {}
    try {
      final pools = await Repo.myPools().timeout(const Duration(seconds: 8));
      final pool = pools.firstOrNull;
      final members = pool == null ? <Member>[] : await Repo.members(pool.id).timeout(const Duration(seconds: 8));
      final me = members.where((m) => m.userId == myId).firstOrNull;
      final isReis = pool != null && pool.ownerId == myId;
      final kids = members.where((m) => m.userId != myId && isChildMember(m.icon)).toList();
      if (isReis) unawaited(Notifications.scheduleKidAgeCheck(kids.isNotEmpty));
      Map<String, dynamic>? data;
      if (pool != null && me != null && (isReis || me.roleTitle == 'Eşi') && kids.isNotEmpty) {
        final prog = await Repo.childWeekProgress(pool.id, week);
        final rows = prog == null ? await Repo.childWeek(pool.id, week) : const <String, (int, int, int, bool)>{};
        final reis = members.where((m) => m.userId == pool.ownerId).firstOrNull;
        data = {
          'week': wk,
          'pool': pool.id,
          'kids': [
            for (final k in kids)
              if (prog?[k.userId] case final r?)
                {
                  'id': k.userId,
                  'label': [kinLabel(viewer: me, target: k, reis: reis), k.firstName].where((x) => x.isNotEmpty).join(' '),
                  'icon': k.icon,
                  'stars': r.$1,
                  'full': r.$2,
                  'prayed': r.$3,
                  'marked': r.$4,
                  'days': r.$5,
                  'given': r.$6,
                }
              else if (rows[k.userId] case final r?)
                {
                  'id': k.userId,
                  'label': [kinLabel(viewer: me, target: k, reis: reis), k.firstName].where((x) => x.isNotEmpty).join(' '),
                  'icon': k.icon,
                  'stars': r.$1,
                  'full': r.$2,
                  'given': r.$4,
                },
          ],
        };
      }
      if (data == null) {
        await AppSettings.prefs.remove(_kidKey);
      } else {
        await AppSettings.prefs.setString(_kidKey, jsonEncode(data));
      }
      if (mounted) setState(() => _kids = data);
    } catch (_) {
      // çevrimdışı / sunucu hatası: telefondaki son kart kalır
    }
  }

  /// "Hediye verildi": ortak işaret (reis ve eşi); kart bir sonraki pazara kadar kalkar.
  Future<void> _markGiven(String childId) async {
    final c = _kids;
    if (c == null || _kidBusy) return;
    setState(() => _kidBusy = true);
    try {
      await Repo.markChildRewardGiven(c['pool'] as String, childId, DateTime.parse(c['week'] as String));
      for (final k in (c['kids'] as List).cast<Map<String, dynamic>>()) {
        if (k['id'] == childId) k['given'] = true;
      }
      await AppSettings.prefs.setString(_kidKey, jsonEncode(c));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(t('Kaydedilemedi. İnternet bağlantını kontrol edip tekrar dene.', 'Could not save. Check your connection and try again.'))));
      }
    } finally {
      if (mounted) setState(() => _kidBusy = false);
    }
  }

  /// Ebeveyn kartı: her çocuk için haftanın yıldızı; hedef tuttuysa 🏆 ve "Hediye verildi".
  Widget _kidsCard() {
    final c = _kids;
    final kids = c == null ? const <Map<String, dynamic>>[] : (c['kids'] as List).cast<Map<String, dynamic>>().where((k) => k['given'] != true).toList();
    if (kids.isEmpty || Pro.isDemo) return const SizedBox.shrink();
    final week = DateTime.parse(c!['week'] as String);
    final f = DateFormat('d MMM', Lang.code);
    final range = '${f.format(week)} – ${f.format(week.add(const Duration(days: 6)))}';
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Text(t('🌱 Çocuklarının haftası', "🌱 Your children's week"), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        Text(
            kids.any((k) => k['marked'] != null)
                ? t('$range · yalnız ebeveyn görür · hedef: işaretlenen vakitlerin %$childGoalPct\'ı kılındı, en az $childGoalMinDays gün',
                    '$range · only parents see this · goal: $childGoalPct% of marked prayers prayed, at least $childGoalMinDays days')
                : t('$range · yalnız ebeveyn görür · hedef $childWeeklyGoal ⭐', '$range · only parents see this · goal $childWeeklyGoal ⭐'),
            style: const TextStyle(fontSize: 11, color: AppColors.onCardMuted)),
        for (final k in kids)
          Builder(builder: (_) {
            // Hedef (71): işaretli vakit oranı; sunucuda 71 yoksa eski sabit yıldız hedefi. Muaf hiç sayılmaz.
            final stars = k['stars'] as int, full = k['full'] as int, goal = childWeeklyGoal;
            final pr = k['prayed'] as int?, mk = k['marked'] as int?, dy = k['days'] as int?;
            final byRate = pr != null && mk != null && dy != null;
            final ok = byRate ? childGoalMet(prayed: pr, marked: mk, days: dy) : stars >= goal;
            final pct = byRate ? childPct(pr, mk) : 0;
            final String line;
            if (!byRate) {
              line = ok
                  ? t('Hedefe ulaştı · $full gün 5 vakit tam', 'Reached the goal · $full full days')
                  : t('Hedefe ${goal - stars} yıldız kaldı · $full gün 5 vakit tam', '${goal - stars} stars to the goal · $full full days');
            } else if (dy < childGoalMinDays) {
              line = t('Bu hafta $dy gün işaretli · hedef için en az $childGoalMinDays gün', '$dy day(s) marked this week · at least $childGoalMinDays days needed');
            } else {
              line = ok
                  ? t('Hedefe ulaştı · %$pct kılındı · $stars ⭐', 'Reached the goal · $pct% prayed · $stars ⭐')
                  : t('%$pct kılındı (hedef %$childGoalPct) · $stars ⭐', '$pct% prayed (goal $childGoalPct%) · $stars ⭐');
            }
            final prog = byRate ? (dy < childGoalMinDays ? 0.0 : pct / childGoalPct) : stars / goal;
            return Padding(
              padding: const EdgeInsets.only(top: 10),
              child: Row(children: [
                MemberIcon(k['icon'] as String, size: 24),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text('${ok ? '🏆 ' : ''}${k['label']}', style: const TextStyle(fontSize: 14, fontWeight: FontWeight.bold)),
                    Text(line, style: const TextStyle(fontSize: 11, color: AppColors.onCardMuted)),
                    const SizedBox(height: 4),
                    ClipRRect(
                      borderRadius: BorderRadius.circular(3),
                      child: LinearProgressIndicator(
                          value: prog.clamp(0.0, 1.0).toDouble(),
                          minHeight: 5,
                          color: ok ? AppColors.gold : AppColors.prayedMint,
                          backgroundColor: AppColors.segmentInactive),
                    ),
                  ]),
                ),
                const SizedBox(width: 8),
                if (ok)
                  TextButton(
                    onPressed: _kidBusy ? null : () => _markGiven(k['id'] as String),
                    child: Text(t('🎁 Hediye verildi', '🎁 Gift given'), style: const TextStyle(fontSize: 12)),
                  )
                else
                  Text(byRate ? '%$pct' : '$stars/$goal ⭐', style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold)),
              ]),
            );
          }),
      ])),
    );
  }

  List<KarneBadge> _badges() {
    return KarneBadges(_view, female: AppSettings.isFemale).all();
  }

  /// Yeni kazanılan rozet / seviye için tebrik bildirimi (ilk açılışta sadece kaydedilir).
  Future<void> _announceNewBadges() async {
    try {
      const k = 'karne.badges2'; // haftalık + Namaz Yolculuğu anahtarları; ilk açılışta sessizce doldurulur
      unawaited(AppSettings.prefs.remove('karne.earnedBadges')); // eski (seri rozetli) liste
      final earned = _badges().where((b) => b.earned).toList();
      final keys = earned.map((b) => b.key).toSet();
      final prev = AppSettings.prefs.getStringList(k);
      // Liste hiç küçülmez: bir kez duyurulan rozet tekrar "yeni" sayılmaz
      await AppSettings.prefs.setStringList(k, {...?prev, ...keys}.toList());
      if (prev == null) return;
      final fresh = earned.where((b) => !prev.contains(b.key)).toList();
      for (var i = 0; i < fresh.length && i < 3; i++) {
        final b = fresh[i];
        final name = b.levelName.isEmpty ? b.title : '${b.title} · ${b.levelName}';
        await Notifications.showFamily(9100 + i, t('🏅 Tebrikler! Yeni rozet: $name', '🏅 Congratulations! New badge: $name'), '${b.emoji} ${b.desc}');
      }
      if (fresh.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text(t('🏅 Yeni rozet: ', '🏅 New badge: ') + fresh.first.title + (fresh.length > 1 ? ' (+${fresh.length - 1})' : ''))));
      }
    } catch (_) {}
  }

  String _k(DateTime d) => DateFormat('yyyy-MM-dd').format(d);
  PrayerStatus _st(DateTime d, String key) => _viewCache[_k(d)]?[key] ?? PrayerStatus.none;
  Map<String, Map<String, PrayerStatus>> _viewCache = const {}; // build başına bir kez ([_view])
  Set<String> _muafWeeks = const {}; // build başına bir kez: kadın kayıtlıda hesap dışı Muaf haftaları (12 Ara 2026)
  bool _inMuafWeek(DateTime d) => _muafWeeks.contains(karneWeekKey(d));

  /// Dönemin günleri (bugün dahil, eskiden yeniye).
  List<DateTime> get _days {
    final n = switch (_period) { _Period.week => 7, _Period.month => 30, _Period.quarter => 90 };
    final t = DateTime.now();
    final today = DateTime(t.year, t.month, t.day);
    return [for (var i = n - 1; i >= 0; i--) today.subtract(Duration(days: i))];
  }

  /// Muaf günler hesaba katılmaz: başarı = kılınan / (toplam − muaf).
  /// Dönemin her günü 5 vakit sayılır, bugün dahil (bkz. [karneScore]).
  (int prayed, int total) _score(Iterable<DateTime> days, [String? key]) =>
      karneScore(_viewCache, days, key: key, muafToday: _muafToday(),
          muafWeeks: _muafWeeks);

  /// Süren Muaf haftasında bugünün henüz Muaf yazılmamış boş vakitleri (vakti girmemişler dahil): puandan çıkar,
  /// gün içinde "kılınmadı" sayılmasın (otomatik Muaf yalnız vakit girince ve Bugün ekranı açılınca yazılır).
  Set<String> _muafToday() {
    if (isGuest || !AppSettings.isFemale) return const {};
    final start = Notifications.muafStart();
    if (start == null) return const {};
    final n = DateTime.now();
    final today = DateTime(n.year, n.month, n.day);
    return Notifications.autoMuafKeys(_data[_k(today)] ?? const {},
        startDay: start.year == today.year && start.month == today.month && start.day == today.day,
        arrived: (_) => true).toSet();
  }

  /// Muaf notu (kullanıcı kararı, 9 Ara 2026): Muaf vakit yükümlülük dışıdır, ne kılındı ne kılınmadı sayılır.
  static String get _muafText => t('🌙 Muaf haftası', '🌙 Excused week');

  (String, Color) _grade(int pct) => pct >= 90
      ? (t('Pekiyi', 'Excellent'), AppColors.prayedMint)
      : pct >= 75
          ? (t('İyi', 'Good'), const Color(0xFF2E7D32))
          : pct >= 50
              ? (t('Orta', 'Fair'), AppColors.gold)
              : (t('Gayret et', 'Keep trying'), AppColors.missed);

  /// 5 vakti de Muaf olan gün: yükümlülük yok, ne tam ne eksik (takvimde ayrı renk).
  bool _muafDay(DateTime d) => prayerKeys.every((k) => _st(d, k) == PrayerStatus.excused);
  static const _muafColor = Color(0xFFDDD6FE);

  /// Dönemde en az bir Muaf vakit var mı (Karne'de Muaf notu yalnız o zaman, yalnız kişinin kendisine).
  /// Muaf görünümü (not, takvim rengi) yalnız kendi cinsiyeti kadın kayıtlı kişide (ailede reisin, bireyselde kendi
  /// seçimi): erkek kayıtlıya, eski Muaf kayıtları kalsa da Muaf notu gösterilmez.
  bool _hasMuaf(Iterable<DateTime> days) =>
      AppSettings.isFemale &&
      days.any((d) => _inMuafWeek(d) || prayerKeys.any((k) => _st(d, k) == PrayerStatus.excused));

  /// Bu ayın bugüne kadarki günleri (takvim lejantı için).
  List<DateTime> _monthDays() {
    final n = DateTime.now();
    return [for (var d = 1; d <= n.day; d++) DateTime(n.year, n.month, d)];
  }

  bool _fullDay(DateTime d) =>
      prayerKeys.every((k) => _st(d, k) == PrayerStatus.prayed || _st(d, k) == PrayerStatus.excused) &&
      prayerKeys.any((k) => _st(d, k) == PrayerStatus.prayed);

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator(color: AppColors.onBackground));
    _viewCache = _view; // puan, rozet ve takvim bu çizimde aynı haritayı okur
    _muafWeeks = AppSettings.isFemale && !isGuest ? karneMuafWeeks(_viewCache) : const {};
    final demo = Pro.isDemo; // demo: kaza kapalı olduğu için kaza bölümleri gizlenir
    final days = _days;
    final (p, tot) = _score(days);
    final pct = tot == 0 ? 0 : (p * 100 / tot).round();
    final (grade, gradeColor) = _grade(pct);
    final muafNote = _hasMuaf(days) || _muafToday().isNotEmpty;
    final perPrayer = {for (final k in prayerKeys) k: _score(days, k)};
    // Kaydı olmayan (misafir, yeni hesap) kullanıcıya not ve "en çok aksatan" gösterilmez.
    final first = karneFirstMarkedDay(_data);
    final hasData = first != null;
    final today0 = DateTime.now();
    // Muaf haftasındayken (bu hafta Muaf günü var ya da Muaf haftası sürüyor) vakit vakit karne gösterilmez
    final muafNow = AppSettings.isFemale && !isGuest && (_inMuafWeek(today0) || Notifications.muafAhead());
    final activeDays = hasData ? DateTime(today0.year, today0.month, today0.day).difference(DateTime.parse(first)).inDays + 1 : 0;
    String? weakest;
    var weakPct = 101;
    for (final k in prayerKeys) {
      if (activeDays < 7) break; // en az 7 günlük kayıt olmadan ipucu verilmez
      final (pp, tt) = perPrayer[k]!;
      if (tt == 0) continue;
      final v = (pp * 100 / tt).round();
      if (v < weakPct) {
        weakPct = v;
        weakest = k;
      }
    }
    var owed = 0, done = 0;
    for (final v in _kaza.values) {
      owed += v.$1;
      done += v.$2;
    }
    final kazaPct = owed == 0 ? 0.0 : (done / owed).clamp(0.0, 1.0).toDouble();
    final badges = _badges();

    return RefreshIndicator(
      onRefresh: () => Future.wait([_load(), _loadKids()]),
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          if (_offline) ...[_offlineBanner(), const SizedBox(height: 12)],
          // ---------- Başlık + dönem + genel not ----------
          Container(
            padding: const EdgeInsets.all(18),
            decoration: BoxDecoration(color: AppColors.emerald, borderRadius: BorderRadius.circular(20)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              Text(_name.isNotEmpty && !isGuest ? t('$_name · Karnesi', "$_name's Report") : t('İbadet Karnesi', 'Worship Report'),
                  style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold, color: Colors.white)),
              const SizedBox(height: 10),
              SegmentedButton<_Period>(
                style: SegmentedButton.styleFrom(
                  backgroundColor: Colors.white.withValues(alpha: 0.12),
                  foregroundColor: Colors.white,
                  selectedBackgroundColor: Colors.white,
                  selectedForegroundColor: AppColors.emerald,
                ),
                showSelectedIcon: false,
                segments: [
                  ButtonSegment(value: _Period.week, label: Text(t('Bu hafta', 'This week'))),
                  ButtonSegment(value: _Period.month, label: Text(t('30 gün', '30 days'))),
                  ButtonSegment(value: _Period.quarter, label: Text(t('3 ay', '3 months'))),
                ],
                selected: {_period},
                onSelectionChanged: (s) => setState(() => _period = s.first),
              ),
              const SizedBox(height: 14),
              if (!hasData)
                Text(
                    _offline
                        ? t('Kayıtların internet gelince yüklenir; yukarıdaki Yenile ile tekrar deneyebilirsin.',
                            'Your records load once you are online; tap Refresh above to try again.')
                        : isGuest
                        ? t('Henüz kayıt yok. Giriş yapıp vakitleri işaretlemeye başlayınca karnen burada oluşur.',
                            'No records yet. Sign in and start marking your prayers; your report will appear here.')
                        : t('Henüz kayıt yok. Bugün sekmesinde vakitleri işaretlemeye başla; karnen burada oluşur.',
                            'No records yet. Start marking your prayers on the Today tab; your report will appear here.'),
                    style: TextStyle(fontSize: 14, height: 1.35, color: Colors.white.withValues(alpha: 0.9)))
              else if (tot == 0)
                // Dönemde değerlendirilecek vakit yok (hepsi Muaf): %0 yazılmaz
                Text(muafNote ? _muafText : t('Bu dönemde değerlendirilecek vakit yok.', 'There are no prayers to assess in this period.'),
                    style: TextStyle(fontSize: 14, height: 1.35, color: Colors.white.withValues(alpha: 0.95)))
              else ...[
              Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
                Text(t('%$pct', '$pct%'), style: const TextStyle(fontSize: 42, fontWeight: FontWeight.bold, color: Colors.white)),
                const SizedBox(width: 10),
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(color: Colors.white, borderRadius: BorderRadius.circular(10)),
                    child: Text(grade, style: TextStyle(fontWeight: FontWeight.bold, color: gradeColor)),
                  ),
                ),
                const Spacer(),
                Padding(
                  padding: const EdgeInsets.only(bottom: 10),
                  child: Text(t('$p / $tot vakit', '$p / $tot prayers'),
                      style: TextStyle(fontSize: 13, color: Colors.white.withValues(alpha: 0.85))),
                ),
              ]),
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                  value: pct / 100,
                  minHeight: 8,
                  backgroundColor: Colors.white.withValues(alpha: 0.2),
                  color: AppColors.prayedMint,
                ),
              ),
              if (muafNote) ...[
                const SizedBox(height: 8),
                Text(_muafText, style: TextStyle(fontSize: 12, height: 1.35, color: Colors.white.withValues(alpha: 0.9))),
              ],
              ],
            ]),
          ),
          const SizedBox(height: 14),
          _kidsCard(),

          // ---------- Vakit vakit karne (kayıt yoksa ve Muaf haftasında gösterilmez; kullanıcı kararı, 12 Ara 2026) ----------
          if (hasData && !muafNow) _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('📋 Vakit Vakit Karne', '📋 Report by Prayer'), style: TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 10),
            for (final k in prayerKeys)
              Builder(builder: (_) {
                final (pp, tt) = perPrayer[k]!;
                final v = tt == 0 ? 0 : (pp * 100 / tt).round();
                final (g, c) = _grade(v);
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 5),
                  child: Row(children: [
                    PrayerIcon(k, size: 16, color: AppColors.emerald, background: AppColors.emeraldContainer),
                    const SizedBox(width: 10),
                    SizedBox(width: 56, child: Text(prayerLabels[k]!, style: const TextStyle(fontWeight: FontWeight.w600))),
                    Expanded(
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(4),
                        child: LinearProgressIndicator(
                            value: v / 100, minHeight: 8, color: c, backgroundColor: AppColors.segmentInactive),
                      ),
                    ),
                    const SizedBox(width: 10),
                    SizedBox(
                      width: 92,
                      child: Text('$pp/$tt · $g',
                          textAlign: TextAlign.right,
                          style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: c)),
                    ),
                  ]),
                );
              }),
            if (weakest != null && weakPct < 100) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(color: AppColors.goldContainer, borderRadius: BorderRadius.circular(12)),
                child: Text(
                  t('💡 En çok aksattığın vakit: ${prayerLabels[weakest]} (%$weakPct). Bu vakte biraz daha özen gösterebilirsin.',
                      '💡 The prayer you miss most: ${prayerLabels[weakest]} ($weakPct%). Try to pay a little more attention to it.'),
                  style: const TextStyle(fontSize: 12, color: Color(0xFF78350F)),
                ),
              ),
            ],
          ])),
          const SizedBox(height: 14),

          // ---------- Aylık takvim ----------
          _card(_calendar()),
          const SizedBox(height: 14),

          // ---------- Kaza ilerlemesi (demo'da gizli) ----------
          if (!demo) _card(Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(t('📿 Kaza İlerlemen', '📿 Your Kaza Progress'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            if (owed == 0)
              Text(t('Kayıtlı kaza borcun yok.', 'You have no recorded kaza prayers.'), style: TextStyle(color: AppColors.onCardMuted))
            else ...[
              ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: LinearProgressIndicator(
                    value: kazaPct, minHeight: 10, color: AppColors.prayedMint, backgroundColor: AppColors.segmentInactive),
              ),
              const SizedBox(height: 6),
              Text(t('$done / $owed eda edildi · %${(kazaPct * 100).round()} · kalan ${owed - done}',
                    '$done / $owed made up · ${(kazaPct * 100).round()}% · ${owed - done} left'),
                  style: const TextStyle(fontSize: 12, color: AppColors.onCardMuted)),
            ],
          ])),
          const SizedBox(height: 14),

          // ---------- Kişisel rozetler (demo'da gizli) ----------
          if (!demo) ...[
          Text(t('🏅 Bu Hafta', '🏅 This Week'),
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.onBackground)),
          Text(t('Pazartesi–pazar; her pazartesi sıfırlanır.', 'Monday–Sunday; resets every Monday.'),
              style: TextStyle(fontSize: 11, color: AppColors.onBackgroundMuted)),
          const SizedBox(height: 8),
          if (badges.any((b) => b.seasonal)) ...[
            Text(t('Mübarek günler', 'Blessed days'), style: TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.onBackgroundMuted)),
            const SizedBox(height: 6),
            for (final b in badges.where((b) => b.seasonal)) _badgeTile(b),
            const SizedBox(height: 6),
          ],
          // Haftalık rozetler (pazartesi–pazar, her pazartesi sıfırlanır)
          for (final b in badges.where((b) => b.lastWeek != null)) _badgeTile(b),
          const SizedBox(height: 8),
          Text(t('🧭 Namaz Yolculuğun', '🧭 Your Prayer Journey'),
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: AppColors.onBackground)),
          const SizedBox(height: 8),
          Text(t('Her rozet bir durak: biriktikçe ilerlersin, sıfırlanmaz.', 'Each badge is a stop: you move on as prayers add up; it never resets.'),
              style: TextStyle(fontSize: 11, color: AppColors.onBackgroundMuted)),
          if (isGuest)
            Text(t('Giriş yapınca yolculuğun kaydedilir.', 'Sign in to keep your journey.'),
                style: TextStyle(fontSize: 11, color: AppColors.onBackgroundMuted)),
          const SizedBox(height: 8),
          // Sabit sıra (all() listesinden): yolculuk durakları
          for (final b in badges.where((b) => !b.seasonal && b.lastWeek == null)) _badgeTile(b),
          ],
          const SizedBox(height: 10),
          Center(
            child: Text(t('Karne sadece senin kayıtlarından hazırlanır · Aile ile Namaz v$_version', 'The report is built only from your own records · Aile ile Namaz v$_version'),
                style: const TextStyle(fontSize: 11, color: AppColors.onBackgroundMuted)),
          ),
        ],
      ),
    );
  }


  static const _tierColors = [Color(0xFFB0703C), Color(0xFF8A94A0), Color(0xFFC8961E), Color(0xFF3B9BB3)];

  /// Rozet satırı: kazanılan altın zeminde (seviyeli ise "1. durak" gibi etiket),
  /// kazanılmayan soluk ve altında ilerleme çubuğu.
  Widget _badgeTile(KarneBadge b) {
    final next = b.nextTarget;
    final prog = next == 0 ? 0.0 : (b.value / next).clamp(0.0, 1.0).toDouble();
    final showBar = !b.maxed && next > 1 && !b.muaf;
    final fem = AppSettings.isFemale; // Muaf sözcüğü ve 🌙 yalnız kadın kayıtlıda; diğerinde nötr
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: b.earned ? AppColors.goldContainer : AppColors.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: b.earned ? AppColors.gold : Colors.transparent),
      ),
      child: Row(children: [
        Opacity(opacity: b.earned ? 1 : 0.35, child: Text(b.muaf && fem ? '🌙' : b.emoji, style: const TextStyle(fontSize: 26))),
        const SizedBox(width: 12),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Row(children: [
              Flexible(child: Text(b.title, style: TextStyle(fontSize: 14, fontWeight: FontWeight.bold, color: b.earned ? AppColors.textPrimary : AppColors.onCard))),
              if (b.levelName.isNotEmpty) ...[
                const SizedBox(width: 6),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: _tierColors[b.level - 1], borderRadius: BorderRadius.circular(6)),
                  child: Text(b.levelName,
                      style: const TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: Colors.white)),
                ),
              ],
            ]),
            Text(b.desc, style: TextStyle(fontSize: 11, color: b.earned ? AppColors.textSecondary : AppColors.onCardMuted)),
            if (b.note.isNotEmpty)
              Text(b.note, style: TextStyle(fontSize: 11, color: b.earned ? AppColors.textSecondary : AppColors.onCardMuted)),
            if (b.lastWeek != null)
              Text(
                  b.lastWeekMuaf
                      ? (fem ? t('Geçen hafta: 🌙 Muaf', 'Last week: 🌙 Excused') : t('Geçen hafta: —', 'Last week: —'))
                      : b.lastWeek! ? t('Geçen hafta: Kazanıldı ✓', 'Last week: Earned ✓') : t('Geçen hafta: Kazanılmadı', 'Last week: Not earned'),
                  style: TextStyle(fontSize: 10, fontWeight: FontWeight.bold, color: b.earned ? AppColors.textSecondary : AppColors.onCardMuted)),
            if (showBar) ...[
              const SizedBox(height: 6),
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: LinearProgressIndicator(
                    value: prog, minHeight: 5, color: AppColors.gold, backgroundColor: AppColors.segmentInactive),
              ),
            ],
          ]),
        ),
        const SizedBox(width: 8),
        Text(
            b.muaf
                ? (fem ? t('Muaf', 'Excused') : '—')
                : b.maxed
                ? t('Kazanıldı ✓', 'Earned ✓')
                : next == 1
                    ? (b.earned ? t('Kazanıldı ✓', 'Earned ✓') : t('Henüz yok', 'Not yet'))
                    : '${b.value.clamp(0, next)}/$next',
            style: TextStyle(
                fontSize: 11, fontWeight: FontWeight.bold, color: b.earned ? const Color(0xFF78350F) : AppColors.onCardFaint)),
      ]),
    );
  }

  /// Bu ayın takvimi: her gün renkli kare (5/5 koyu yeşil, kısmi açık, kılınmadı kırmızı, boş gri).
  Widget _calendar() {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, 1);
    final daysInMonth = DateTime(now.year, now.month + 1, 0).day;
    final lead = first.weekday - 1; // Pazartesi başlar
    Color colorFor(DateTime d) {
      if (d.isAfter(now)) return Colors.transparent;
      final prayed = prayerKeys.where((k) => _st(d, k) == PrayerStatus.prayed).length;
      final missed = prayerKeys.where((k) => _st(d, k) == PrayerStatus.missed).length;
      if (AppSettings.isFemale && (_muafDay(d) || _inMuafWeek(d))) return _muafColor; // Muaf haftası: hesap dışı
      if (_fullDay(d)) return Colors.white;
      if (prayed > 0) return AppColors.prayedMint;
      if (missed > 0) return AppColors.missedCoral;
      return AppColors.segmentInactive;
    }

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Text('🗓 ${DateFormat('MMMM y', Lang.code).format(now)}',
          style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
      const SizedBox(height: 10),
      Row(children: [
        for (final w in Lang.isEn ? const ['Mo', 'Tu', 'We', 'Th', 'Fr', 'Sa', 'Su'] : const ['Pt', 'Sa', 'Ça', 'Pe', 'Cu', 'Ct', 'Pz'])
          Expanded(
              child: Text(w,
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 11, color: AppColors.onCardFaint))),
      ]),
      const SizedBox(height: 4),
      GridView.count(
        crossAxisCount: 7,
        shrinkWrap: true,
        physics: const NeverScrollableScrollPhysics(),
        mainAxisSpacing: 4,
        crossAxisSpacing: 4,
        children: [
          for (var i = 0; i < lead; i++) const SizedBox(),
          for (var d = 1; d <= daysInMonth; d++)
            Builder(builder: (_) {
              final day = DateTime(now.year, now.month, d);
              final c = colorFor(day);
              final today = d == now.day;
              return Container(
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  color: c,
                  borderRadius: BorderRadius.circular(6),
                  border: today ? Border.all(color: AppColors.gold, width: 2) : null,
                ),
                child: Text('$d',
                    style: TextStyle(
                        fontSize: 11,
                        fontWeight: FontWeight.w600,
                        color: AppColors.textPrimary)),
              );
            }),
        ],
      ),
      const SizedBox(height: 8),
      Wrap(spacing: 10, runSpacing: 4, children: [
        _legend(Colors.white, t('5 vakit', 'All 5')),
        _legend(AppColors.prayedMint, t('Kısmen', 'Partly')),
        _legend(AppColors.missedCoral, t('Kılınmadı', 'Missed')),
        _legend(AppColors.segmentInactive, t('İşaretsiz', 'Unmarked')),
        if (_hasMuaf(_monthDays())) _legend(_muafColor, t('🌙 Muaf haftası', '🌙 Excused week')),
      ]),
    ]);
  }

  Widget _legend(Color c, String label) => Row(mainAxisSize: MainAxisSize.min, children: [
        Container(width: 12, height: 12, decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(3))),
        const SizedBox(width: 4),
        Text(label, style: const TextStyle(fontSize: 11, color: AppColors.onCardMuted)),
      ]);

  /// İnternet yok bandı: son güncelleme zamanı (telefonda kayıt yoksa açıklama) + yenile.
  Widget _offlineBanner() {
    const c = Color(0xFF78350F);
    final at = _cachedAt;
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      decoration: BoxDecoration(color: AppColors.goldContainer, borderRadius: BorderRadius.circular(14)),
      child: Row(children: [
        const Icon(Icons.wifi_off, color: c, size: 20),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
              at != null
                  ? t('İnternet yok · son güncelleme ${DateFormat('dd.MM.yyyy HH:mm').format(at)}',
                      'No internet · last updated ${DateFormat('dd.MM.yyyy HH:mm').format(at)}')
                  : t('İnternet yok: karnen bağlantı gelince yüklenir.', 'No internet: your report loads when you are online.'),
              style: const TextStyle(fontSize: 12, color: c)),
        ),
        TextButton(onPressed: _load, child: Text(t('Yenile', 'Refresh'), style: const TextStyle(color: c, fontWeight: FontWeight.bold))),
      ]),
    );
  }

  Widget _card(Widget child) => Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppColors.card,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: Colors.transparent),
        ),
        child: onCardTheme(child),
      );
}
