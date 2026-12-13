import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart' show DateFormat;

import '../cuma_reminder.dart';
import '../data.dart';
import '../lang.dart';
import '../local_store.dart';
import '../location.dart';
import '../log.dart';
import '../models.dart';
import '../notifications.dart';
import '../prayer_times.dart';
import '../settings.dart';
import '../sync_logic.dart';
import '../theme.dart';
import '../widgets/dini_gun_card.dart';
import '../widgets/kerahat_card.dart';
import '../widgets/login_required.dart';
import '../widgets/prayer_icon.dart';
import '../widgets/qibla_card.dart';

/// "Bugün" sekmesi: karşılama, SIRADAKİ VAKİT, vakit kartları, kıble.
/// Vakte dokundukça Kıldı → Kılmadı → Muaf → Bekliyor sırasıyla ilerler.
class TodayScreen extends StatefulWidget {
  const TodayScreen({super.key});

  @override
  State<TodayScreen> createState() => _TodayScreenState();
}

class _TodayScreenState extends State<TodayScreen> {
  Map<String, PrayerStatus> _today = {};
  Map<String, PrayerStatus> _yesterday = {};
  bool _showYesterday = false;
  DayTimes? _times;
  DayTimes? _tomorrow;
  String _name = '';
  bool _loading = true;
  Timer? _ticker;

  void _onLocation() => _load();

  @override
  void initState() {
    super.initState();
    LocationHelper.version.addListener(_onLocation);
    CumaReminder.genderChanged.addListener(_onLocation); // Muaf seçeneği ve Cuma etiketi güncellensin
    LocalStore.queueChanged.addListener(_onQueue);
    Repo.rejectNotice.addListener(_onRejected);
    Repo.excusedBlocked.addListener(_onExcusedBlocked);
    _load();
    // Geri sayım için dakikada bir yenile (saniyelik yenileme pil harcar).
    _ticker = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted) return;
      // Gün değiştiyse her şeyi yeniden yükle
      if (_times != null && !_isSameDay(_times!.date, DateTime.now())) {
        _load();
      } else {
        setState(() {});
        unawaited(_autoMuaf()); // yeni giren vakit Muaf haftasındaysa
      }
    });
  }

  @override
  void dispose() {
    LocationHelper.version.removeListener(_onLocation);
    CumaReminder.genderChanged.removeListener(_onLocation);
    LocalStore.queueChanged.removeListener(_onQueue);
    Repo.rejectNotice.removeListener(_onRejected);
    Repo.excusedBlocked.removeListener(_onExcusedBlocked);
    _ticker?.cancel();
    super.dispose();
  }

  bool _isSameDay(DateTime a, DateTime b) => a.year == b.year && a.month == b.month && a.day == b.day;

  String _yesterdayStr() =>
      DateFormat('yyyy-MM-dd').format(DateTime.now().subtract(const Duration(days: 1)));

  Future<void> _load() async {
    final now = DateTime.now();
    // Vakitler (önbellekten anında gelir) ve sunucu verisi paralel
    final timesF = Future.wait([
      PrayerTimesService.forDate(now),
      PrayerTimesService.forDate(now.add(const Duration(days: 1))),
    ]);
    if (_loading) {
      // İlk açılış: sunucuyu beklemeden telefondaki son bilinen kayıtla göster (çevrimdışıdaki gibi).
      // Yükleme sürerken yapılan işaret kaybolmaz: dayPrayers bekleyen kuyruğu sunucu cevabının üstüne koyar.
      _today = LocalStore.day(todayStr());
      _yesterday = LocalStore.day(_yesterdayStr());
      _name = isGuest ? t('Misafir', 'Guest') : AppSettings.prefs.getString('myName') ?? '';
      _canExcuse = isGuest || AppSettings.prefs.getString('cuma.myGender') == 'f';
      final times = await timesF;
      if (!mounted) return;
      setState(() {
        _times = times[0];
        _tomorrow = times[1];
        _loading = false;
      });
    }
    try {
      final results = await Future.wait<dynamic>([
        Repo.dayPrayers([myId], todayStr()),
        Repo.dayPrayers([myId], _yesterdayStr()),
        Repo.myDisplayName(),
        Repo.canExcuse(),
      ]);
      _canExcuse = results[3] as bool;
      _today = (results[0] as Map<String, Map<String, PrayerStatus>>)[myId] ?? {};
      _yesterday = (results[1] as Map<String, Map<String, PrayerStatus>>)[myId] ?? {};
      _name = results[2] as String;
      _serverLoaded = true;
    } catch (_) {
      // Çevrimdışı: vakitler yine gösterilir
    }
    final times = await timesF;
    if (!mounted) return;
    setState(() {
      _times = times[0];
      _tomorrow = times[1];
      _loading = false;
    });
    unawaited(_autoMuaf());
  }

  bool _canExcuse = true;

  /// Muaf haftası (kullanıcının bugüne koyduğu 2 Muaf, o gün dahil 7 gün, bu telefonda): vakti girmiş boş vakitler (bugün ve
  /// sunucunun kabul ettiği önceki 2 gün) Muaf yazılır ki Karne puanı bozulmasın. Vakti girmemiş
  /// vakte yazılmaz; yazılan vakit dokunarak değiştirilebilir ve bu oturumda yeniden yazılmaz. Bugün 2 vakit
  /// Kıldı / Kılmadı işaretlenince hafta bozulur, yazım durur. Başka telefondaki işaret ezilmesin diye yalnız sunucudan yüklemeden sonra.
  final _autoMuafDone = <String>{};
  int _autoMuafEpoch = 0; // hafta başlangıcı değişince _autoMuafDone sıfırlanır
  final _autoMuafFetched = <String>{}; // 2 gün öncesi oturumda bir kez sunucudan okunur
  bool _muafAheadNow = false; // build başına bir kez hesaplanır
  bool _autoMuafRunning = false;
  bool _muafDaysStale = false; // hafta durumu sunucudan değişti: günler yeniden okunana kadar yazılmaz
  bool _serverLoaded = false;
  Future<void> _autoMuaf() async {
    if (isGuest || !_canExcuse || !_serverLoaded || _autoMuafRunning) return;
    _autoMuafRunning = true;
    try {
      // Hafta durumu önce sunucuyla eşitlenir (oturum kapanınca / telefon değişince kaybolmasın)
      if (await Repo.syncMuafWeek()) _muafDaysStale = true;
      await Repo.confirmPendingBreak(); // uygulama 1 dk dolmadan kapandıysa bekleyen bozulmaya karar ver
      if (Notifications.breakPending() != null) return; // bozulma kararı beklerken boş vakitlere Muaf yazılmaz
      // Durum başka telefondan geldiyse bugün ve dün önce sunucudan okunur: oradaki işaretlerin (ilk Muaf,
      // sonradan Kıldı) üstüne eski kopyayla Muaf yazılmasın. Okunamazsa bu tur yazılmaz, sonraki tur dener.
      if (_muafDaysStale) {
        if (!await Repo.loadMyDay(todayStr()) || !await Repo.loadMyDay(_yesterdayStr())) return;
        _muafDaysStale = false;
        if (!mounted) return;
        setState(() {
          _today = LocalStore.day(todayStr());
          _yesterday = LocalStore.day(_yesterdayStr());
        });
      }
      // Hafta geri alınıp yeniden başladıysa önceki yazımlar boşaltılmıştır: yeniden yazılabilsin
      if (_autoMuafEpoch != Notifications.muafEpoch) {
        _autoMuafEpoch = Notifications.muafEpoch;
        _autoMuafDone.clear();
      }
      final now = DateTime.now();
      final times = _times;
      final rec = Notifications.muafRecord();
      final start = rec.start;
      if (!mounted || start == null) return;
      // Kaçırılan günler de (hafta bitmiş ya da sonradan bozulmuş olsa da, bozulduğu günden öncekiler) doldurulur
      for (final day in Notifications.muafFillDays(start: start, broken: rec.broken, now: now)) {
        // UTC ile: yaz saati geçişinde gün farkı 23 saat çıkıp yanlış güne düşmesin
        final back = DateTime.utc(now.year, now.month, now.day).difference(DateTime.utc(day.year, day.month, day.day)).inDays;
        // Bugün için vakit saatleri gerekir; yoksa yalnız geçmiş günler yazılır
        if (back == 0 && (times == null || !_isSameDay(times.date, now))) continue;
        final date = Notifications.dateKey(day);
        // Sunucunun kabul etmeyeceği güne (İstanbul tarihine göre) yazılmaz: kayıt reddedilip uyarı çıkmasın
        if (!isPrayerDateWritable(date, now)) continue;
        // 2 gün önce bu ekranda yüklenmiyor: önce sunucudaki son hâli alınır; okunamazsa o güne yazılmaz
        if (back == 2 && !_autoMuafFetched.contains(date)) {
          if (!await Repo.loadMyDay(date)) continue;
          _autoMuafFetched.add(date);
        }
        final cur = LocalStore.day(date);
        final keys = Notifications.autoMuafKeys(cur,
            startDay: _isSameDay(day, start), arrived: (k) {
          if (back > 0) return true;
          final tt = times!;
          return !tt.at(tt.timeFor(k)).isAfter(now);
        });
        for (final k in keys) {
          // Her yazımdan hemen önce: hâlâ boş mu, gün hâlâ yazılacaklar arasında mı (aradaki dokunuş ezilmesin)
          final r = Notifications.muafRecord();
          if (r.start != start || !Notifications.muafFillDays(start: r.start, broken: r.broken, now: now).contains(day)) return;
          if ((LocalStore.day(date)[k] ?? PrayerStatus.none) != PrayerStatus.none) continue;
          if (!_autoMuafDone.add('$date|$k')) continue;
          await Repo.setPrayer(key: k, status: PrayerStatus.excused, date: date, autoMuaf: true);
          if (!mounted) return;
          setState(() {
            if (back == 0) _today = {..._today, k: PrayerStatus.excused};
            if (back == 1) _yesterday = {..._yesterday, k: PrayerStatus.excused};
          });
        }
      }
    } catch (e) {
      Log.warn('muaf haftası', e);
    } finally {
      _autoMuafRunning = false;
    }
  }

  // Erkeklerde: Kıldı → Kılmadı → Bekliyor (Muaf yok)
  PrayerStatus _next(PrayerStatus s) => switch (s) {
        PrayerStatus.none => PrayerStatus.prayed,
        PrayerStatus.prayed => PrayerStatus.missed,
        PrayerStatus.missed => _canExcuse ? PrayerStatus.excused : PrayerStatus.none,
        PrayerStatus.excused => PrayerStatus.none,
      };

  Map<String, PrayerStatus> get _current => _showYesterday ? _yesterday : _today;

  /// Bekleyen kayıtlar değişti: vakitlerin telefon / bulut işareti yenilenir (uyarı gösterilmez).
  void _onQueue() {
    if (mounted) setState(() {});
  }

  bool _excusedWarned = false; // açılış başına bir kez
  void _onExcusedBlocked() {
    if (!mounted || isGuest) return;
    if (!_excusedWarned) {
      _excusedWarned = true;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(t('⚠️ "Muaf" yalnız kadın olarak kayıtlı (ailede reisin teyit ettiği) kişide kaydedilir; işaretin kaydedilmedi, vakit Bekliyor\'a döndü.',
            '⚠️ "Excused" is saved only for people recorded as female (confirmed by the head of family in a family); your mark was not saved and the prayer is back to Pending.')),
        duration: const Duration(seconds: 6),
      ));
    }
    unawaited(_load()); // Muaf seçeneği ve vakitler sunucudaki son duruma göre
  }

  void _onRejected() {
    if (!mounted || isGuest) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(
      content: Text(t('⚠️ Bir kayıt sunucu tarafından kabul edilmedi ve buluta gönderilmedi. Kontrol edip tekrar işaretle.', '⚠️ A record was rejected by the server and not saved to the cloud. Please check and mark it again.')),
      duration: Duration(seconds: 5),
    ));
    unawaited(_load()); // ekran buluttaki son duruma döner
  }

  Future<void> _toggle(String key) async {
    if (isGuest) return showLoginRequired(context, t('Vakit işaretlemek', 'mark prayers'));
    final map = _current;
    final next = _next(map[key] ?? PrayerStatus.none);
    final before = Map<String, PrayerStatus>.from(map);
    final updated = {...map, key: next};
    setState(() {
      if (_showYesterday) {
        _yesterday = updated;
      } else {
        _today = updated;
      }
    });
    try {
      await Repo.setPrayer(
        key: key,
        status: next,
        date: _showYesterday ? _yesterdayStr() : null,
      );
      // Muaf haftası geri alındıysa otomatik Muaf'lar Bekliyor'a döndü: ekran telefondaki kayda eşitlenir
      if (mounted) setState(() {
        _today = LocalStore.day(todayStr());
        _yesterday = LocalStore.day(_yesterdayStr());
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        if (_showYesterday) {
          _yesterday = before;
        } else {
          _today = before;
        }
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(t('Kaydedilemedi. İnternet bağlantını kontrol et.', 'Could not save. Check your internet connection.'))),
      );
    }
  }

  /// Cuma günü öğle kartı "Cuma Namazı 🕌" olarak görünür (kadında normal Öğle).
  String _prayerName(String key) =>
      key == 'dhuhr' && !_showYesterday && DateTime.now().weekday == DateTime.friday && !AppSettings.isFemale
          ? t('Cuma Namazı 🕌', 'Friday Prayer 🕌')
          : prayerLabels[key]!;

  bool _arrived(String key) {
    if (_showYesterday) return true;
    // Vakitler henüz yüklenmediyse işaretlemeye izin verme (gelecek vakit yanlışlıkla işaretlenmesin).
    if (_times == null) return false;
    return !_times!.at(_times!.timeFor(key)).isAfter(DateTime.now());
  }

  int get _prayedCount => prayerKeys.where((k) => _current[k] == PrayerStatus.prayed).length;

  @override
  Widget build(BuildContext context) {
    if (_loading) return const Center(child: CircularProgressIndicator(color: AppColors.onBackground));
    _muafAheadNow = !isGuest && _canExcuse && Notifications.muafAhead();
    return RefreshIndicator(
      onRefresh: _load,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 24),
        children: [
          _greeting(),
          const SizedBox(height: 10),
          _dayToggle(),
          const SizedBox(height: 12),
          if (!_showYesterday) ...[
            // Tarih anahtarı: gece yarısı geçince kart yeniden kurulur (yeni günün kartı / yeni yılın takvimi)
            DiniGunCard(key: ValueKey(DateFormat('yyyy-MM-dd').format(DateTime.now()))),
            _heroCard(),
            const SizedBox(height: 16),
          ] else ...[
            _yesterdayInfo(),
            const SizedBox(height: 12),
          ],
          _trackingHeader(),
          const SizedBox(height: 12),
          for (final k in prayerKeys) ...[
            _prayerCard(k),
            const SizedBox(height: 8),
          ],
          const SizedBox(height: 8),
          if (!_showYesterday) KerahatCard(day: _times!),
          if (!_showYesterday) const SizedBox(height: 10),
          if (!_showYesterday) const QiblaCard(),
        ],
      ),
    );
  }

  Widget _greeting() {
    final date = DateFormat('d MMMM y, EEEE', Lang.code).format(DateTime.now());
    return Row(
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'AİLE İLE NAMAZ',
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 0.8),
              ),
              Text(
                _name.isEmpty ? t('Selamün aleyküm', 'Assalamu alaikum') : t('Selamün aleyküm,\n$_name', 'Assalamu alaikum,\n$_name'),
                style: const TextStyle(fontSize: 22, fontWeight: FontWeight.bold, color: AppColors.onBackground, height: 1.25),
              ),
              const SizedBox(height: 2),
              Row(children: [
                const Icon(Icons.calendar_today_outlined, size: 13, color: AppColors.onBackgroundMuted),
                const SizedBox(width: 5),
                Flexible(
                  child: Text(
                    date,
                    style: const TextStyle(fontSize: 12, color: AppColors.onBackgroundMuted),
                  ),
                ),
              ]),
            ],
          ),
        ),
      ],
    );
  }

  Widget _dayToggle() {
    Widget seg(String label, bool selected, VoidCallback onTap) => Expanded(
          child: GestureDetector(
            onTap: onTap,
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 150),
              padding: const EdgeInsets.symmetric(vertical: 8),
              decoration: BoxDecoration(
                color: selected ? AppColors.emerald : Colors.transparent,
                borderRadius: BorderRadius.circular(10),
              ),
              child: Text(
                label,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  fontSize: 13,
                  color: selected ? Colors.white : AppColors.textSecondary,
                ),
              ),
            ),
          ),
        );
    return Container(
      padding: const EdgeInsets.all(4),
      decoration: BoxDecoration(
        color: AppColors.emeraldContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(children: [
        seg(t('← Dün', '← Yesterday'), _showYesterday, () => setState(() => _showYesterday = true)),
        seg(t('Bugün', 'Today'), !_showYesterday, () => setState(() => _showYesterday = false)),
      ]),
    );
  }

  Widget _yesterdayInfo() => Container(
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: AppColors.goldContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Text(
          t('Dünkü namazlarını görüntülüyorsun. Unuttuğun veya kıldığın vakitleri işaretleyebilirsin.', 'You are viewing yesterday\'s prayers. You can mark the ones you forgot or prayed.'),
          style: TextStyle(fontSize: 12, color: Color(0xFF78350F)),
        ),
      );

  Widget _heroCard() {
    final pt = _times!;
    final n = PrayerTimesService.next(pt, _tomorrow ?? pt);
    final mins = n.remaining.inMinutes;
    final h = mins ~/ 60, m = mins % 60;
    final white85 = Colors.white.withValues(alpha: 0.85);
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
      decoration: BoxDecoration(
        color: AppColors.emerald,
        borderRadius: BorderRadius.circular(20),
        boxShadow: const [BoxShadow(color: Color(0x22000000), blurRadius: 6, offset: Offset(0, 2))],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(children: [
            Icon(Icons.notifications, size: 14, color: Colors.white),
            SizedBox(width: 5),
            Text(t('SIRADAKİ VAKİT', 'NEXT PRAYER'),
                style: TextStyle(fontSize: 11, fontWeight: FontWeight.bold, color: Colors.white, letterSpacing: 1)),
          ]),
          const SizedBox(height: 10),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(n.name, style: const TextStyle(fontSize: 26, fontWeight: FontWeight.bold, color: Colors.white)),
                    Text(h > 0 ? t('$h sa $m dk sonra', 'in $h h $m min') : t('$m dk sonra', 'in $m min'),
                        style: TextStyle(fontSize: 13, color: white85, fontWeight: FontWeight.w500)),
                  ],
                ),
              ),
              Text(n.time, style: const TextStyle(fontSize: 34, fontWeight: FontWeight.bold, color: Colors.white)),
            ],
          ),
          const SizedBox(height: 12),
          // Günün tüm vakitleri
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              for (final (name, time) in pt.all)
                Column(children: [
                  Text(name, style: TextStyle(fontSize: 10, color: white85)),
                  const SizedBox(height: 2),
                  Text(time,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.bold,
                        color: name == n.name ? Colors.white : Colors.white.withValues(alpha: 0.7),
                      )),
                ]),
            ],
          ),
          const SizedBox(height: 10),
          Divider(color: Colors.white.withValues(alpha: 0.2), height: 1),
          const SizedBox(height: 10),
          Text(
            pt.fromDiyanet
                ? t('Diyanet İşleri Başkanlığı hesaplama yöntemiyle, bulunduğun konuma göre vakitler.', 'Prayer times for your location, using the Diyanet (Turkish Presidency of Religious Affairs) method.')
                : t(
                    '≈ Yaklaşık vakit: internet olmadığı için cihazda hesaplandı, birkaç dakika sapabilir. '
                        'İnternet gelince Diyanet vaktiyle düzeltilir.',
                    '≈ Approximate time: calculated on the phone because there is no internet; may be off by a few minutes. '
                        'It is corrected with the Diyanet time once online.',
                  ),
            style: TextStyle(fontSize: 11, color: white85, height: 1.35),
          ),
        ],
      ),
    );
  }

  Widget _trackingHeader() {
    final map = _current;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(_showYesterday ? t('Dünün takibi', 'Yesterday\'s tracking') : t('Bugünün takibi', 'Today\'s tracking'),
                style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: AppColors.onBackground)),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
              decoration: BoxDecoration(color: AppColors.emeraldContainer, borderRadius: BorderRadius.circular(8)),
              child: Text('$_prayedCount/5',
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.bold, color: AppColors.emerald)),
            ),
          ],
        ),
        const SizedBox(height: 2),
        Text(t('Niyetinle başla; küçük bir işaret sürdürülebilirliği güçlendirir.', 'Start with your intention; a small mark helps you keep going.'),
            style: TextStyle(fontSize: 12, color: AppColors.onBackgroundMuted, height: 1.3)),
        const SizedBox(height: 8),
        Row(children: [
          for (var i = 0; i < prayerKeys.length; i++) ...[
            if (i > 0) const SizedBox(width: 5),
            Expanded(
              child: Container(
                height: 5,
                decoration: BoxDecoration(
                  color: map[prayerKeys[i]] == PrayerStatus.prayed ? AppColors.emerald : AppColors.segmentInactive,
                  borderRadius: BorderRadius.circular(3),
                ),
              ),
            ),
          ],
        ]),
        const SizedBox(height: 6),
        Text(isGuest ? t('Giriş yaptıktan sonra vakitleri işaretleyebilirsin.', 'You can mark prayers after you sign in.') : _canExcuse ? t('Vakite dokundukça Kıldı → Kılmadı → Muaf → Bekliyor sırasıyla ilerler.', 'Each tap cycles Prayed → Missed → Excused → Pending.') : t('Vakite dokundukça Kıldı → Kılmadı → Bekliyor sırasıyla ilerler.', 'Each tap cycles Prayed → Missed → Pending.'),
            style: const TextStyle(fontSize: 11, color: AppColors.onBackgroundMuted)),
      ],
    );
  }

  Widget _prayerCard(String key) {
    final status = _current[key] ?? PrayerStatus.none;
    final arrived = _arrived(key);
    final time = _times?.timeFor(key) ?? '';
    // Muaf haftasında vakti girmemiş boş vakit "— Muaf" görünür (vakti girince Muaf yazılır)
    final muafAhead = !_showYesterday && !isGuest && _canExcuse && status == PrayerStatus.none && _muafAheadNow;
    final (statusText, statusColor) = !arrived
        ? (muafAhead
            ? (t('— Muaf', '— Excused'), const Color(0xFFE5E7EB))
            : (t('Vakti henüz girmedi', 'Not time yet'), Colors.white.withValues(alpha: 0.65)))
        : switch (status) {
            PrayerStatus.prayed => (t('✓ Kılındı', '✓ Prayed'), Colors.white),
            PrayerStatus.missed => (t('✕ Kılınmadı', '✕ Missed'), AppColors.missedCoral),
            PrayerStatus.excused => (t('— Muaf', '— Excused'), const Color(0xFFE5E7EB)),
            PrayerStatus.none => (t('Dokunarak işaretle', 'Tap to mark'), Colors.white.withValues(alpha: 0.75)),
          };
    return Material(
      color: arrived ? AppColors.emerald : AppColors.emerald.withValues(alpha: 0.7),
      borderRadius: BorderRadius.circular(16),
      elevation: 1,
      child: InkWell(
        borderRadius: BorderRadius.circular(16),
        onTap: () {
          if (arrived) {
            _toggle(key);
          } else {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(t('${_prayerName(key)} vakti $time\'de girecek.', '${_prayerName(key)} starts at $time.'))),
            );
          }
        },
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Container(
                width: 38,
                height: 38,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: arrived ? 0.16 : 0.10),
                  borderRadius: BorderRadius.circular(10),
                ),
                alignment: Alignment.center,
                child: PrayerIcon(key, size: 20, color: Colors.white.withValues(alpha: 0.92)),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(_prayerName(key),
                        style: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold, color: Colors.white)),
                    Row(mainAxisSize: MainAxisSize.min, children: [
                      Flexible(
                        child: Text(statusText,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: statusColor,
                              fontWeight: arrived && status != PrayerStatus.none ? FontWeight.bold : FontWeight.normal,
                            )),
                      ),
                      if (arrived && status != PrayerStatus.none && !isGuest) _syncMark(key),
                    ]),
                  ],
                ),
              ),
              if (time.isNotEmpty && !_showYesterday) ...[
                Text(time, style: const TextStyle(fontSize: 17, fontWeight: FontWeight.bold, color: Colors.white)),
                const SizedBox(width: 12),
              ],
              arrived ? _statusCircle(status) : _lockCircle(),
            ],
          ),
        ),
      ),
    );
  }

  /// Sessiz senkron işareti: telefon simgesi = telefonda bekliyor (internet gelince kendiliğinden gider) /
  /// bulut = buluta kaydedildi (13 Ara 2026: saat simgesi "vakit bekliyor" ile karışıyordu). Uyarı göstermez; dokununca kısa açıklama verir.
  Widget _syncMark(String key) {
    final day = _showYesterday ? _yesterdayStr() : todayStr();
    final pending = LocalStore.isPrayerPending(day, key);
    return Tooltip(
      message: pending ? t('Telefonda bekliyor; internet gelince kendiliğinden buluta gider', 'Waiting on the phone; it goes to the cloud automatically when online') : t('Buluta kaydedildi', 'Saved to the cloud'),
      triggerMode: TooltipTriggerMode.tap,
      child: Padding(
        padding: const EdgeInsets.only(left: 6),
        child: Icon(
          pending ? Icons.phone_android : Icons.cloud_done,
          size: 12,
          color: pending ? AppColors.goldContainer : Colors.white.withValues(alpha: 0.85), // bekleyen altın sarısı
          semanticLabel: pending ? t('Telefonda bekliyor', 'Waiting on the phone') : t('Buluta kaydedildi', 'Saved to the cloud'),
        ),
      ),
    );
  }

  Widget _lockCircle() => Container(
        width: 26,
        height: 26,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.16),
          shape: BoxShape.circle,
          border: Border.all(color: Colors.white.withValues(alpha: 0.35)),
        ),
        child: Icon(Icons.lock, size: 13, color: Colors.white.withValues(alpha: 0.8)),
      );

  Widget _statusCircle(PrayerStatus status) {
    const size = 26.0;
    return switch (status) {
      PrayerStatus.prayed => Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(color: Colors.white, shape: BoxShape.circle),
          child: const Icon(Icons.check, size: 16, color: AppColors.emerald),
        ),
      PrayerStatus.missed => Container(
          width: size,
          height: size,
          decoration: const BoxDecoration(color: AppColors.missed, shape: BoxShape.circle),
          child: const Icon(Icons.close, size: 15, color: Colors.white),
        ),
      PrayerStatus.excused => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(color: Colors.white.withValues(alpha: 0.3), shape: BoxShape.circle),
          child: const Icon(Icons.remove, size: 15, color: Colors.white),
        ),
      PrayerStatus.none => Container(
          width: size,
          height: size,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white.withValues(alpha: 0.5), width: 1.8),
          ),
        ),
    };
  }
}
