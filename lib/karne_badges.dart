import 'package:intl/intl.dart' show DateFormat;

import 'dini_gunler.dart';
import 'lang.dart';
import 'models.dart';

String _dayKey(DateTime d) => DateFormat('yyyy-MM-dd').format(d);

/// Kullanıcının ilk işaretlediği gün (yyyy-MM-dd); hiç kaydı yoksa null (ör. misafir, yeni hesap).
String? karneFirstMarkedDay(Map<String, Map<String, PrayerStatus>> data) {
  String? first;
  data.forEach((day, m) {
    if (m.values.every((s) => s == PrayerStatus.none)) return;
    if (first == null || day.compareTo(first!) < 0) first = day;
  });
  return first;
}

/// Günün pazartesisi (yyyy-MM-dd): Karne haftası pazartesi–pazar.
String karneWeekKey(DateTime d) => _dayKey(DateTime(d.year, d.month, d.day - (d.weekday - 1)));

/// Gün Muaf günü mü: en az 2 vakit Muaf (Muaf haftasını başlatan kuralla aynı; tek yanlış dokunuş haftayı gizlemesin).
bool karneMuafDayOf(Map<String, PrayerStatus>? m) =>
    m != null && m.values.where((s) => s == PrayerStatus.excused).length >= 2;

/// Muaf haftaları (kullanıcı kararı, 12 Ara 2026): içinde en az bir Muaf günü ([karneMuafDayOf]) olan pazartesi–pazar haftaları.
/// Kadın kayıtlının kendi Karne'sinde bu haftalar hesap dışıdır (puan, hedef, rozet); Muaf'ın düştüğü ve bittiği
/// hafta dahil, Karne sonraki pazartesi yeniden başlar.
Set<String> karneMuafWeeks(Map<String, Map<String, PrayerStatus>> data) => {
      for (final e in data.entries)
        if (karneMuafDayOf(e.value)) karneWeekKey(DateTime.parse(e.key)),
    };

/// Karne puanı (kılınan, toplam). Dönemin her günü 5 vakit sayılır (hafta 7x5, ay 30x5);
/// bugünün 5 vakti de baştan paydadadır, işaretlenmemiş vakit "kılınmadı" sayılır.
/// Sayılmayanlar: muaf vakitler, süren Muaf haftasında bugünün Muaf yazılacak boş vakitleri ([muafToday]) ve
/// [muafWeeks] haftalarının bütün günleri. Hiç kaydı olmayan kullanıcıda (misafir, yeni hesap) puan 0/0.
(int prayed, int total) karneScore(
  Map<String, Map<String, PrayerStatus>> data,
  Iterable<DateTime> days, {
  String? key,
  DateTime? now,
  Set<String> muafToday = const {},
  Set<String> muafWeeks = const {},
}) {
  final first = karneFirstMarkedDay(data);
  if (first == null) return (0, 0);
  final today = _dayKey(now ?? DateTime.now());
  var p = 0, t = 0;
  for (final d in days) {
    final dk = _dayKey(d);
    if (dk.compareTo(today) > 0) continue;
    if (muafWeeks.isNotEmpty && muafWeeks.contains(karneWeekKey(d))) continue; // Muaf haftası: hesap dışı
    for (final k in key == null ? prayerKeys : [key]) {
      final s = data[dk]?[k] ?? PrayerStatus.none;
      if (s == PrayerStatus.excused) continue;
      if (dk == today && s == PrayerStatus.none && muafToday.contains(k)) continue; // süren Muaf haftası
      t++;
      if (s == PrayerStatus.prayed) p++;
    }
  }
  return (p, t);
}

/// Karne rozeti: haftalık rozet ya da Namaz Yolculuğu'nda bir durak. [tiers] varsa her eşik bir duraktır
/// (1. durak, 2. durak…). Duraklar birikimle gelir: seri, sıfırlama ya da ceza yoktur.
class KarneBadge {
  final String id, emoji, title, desc;
  final int value;
  final int target; // seviyesiz rozette hedef; seviyelide bir sonraki seviyenin hedefi
  final List<int>? tiers;
  final bool seasonal; // mübarek gün rozeti (yalnızca o dönem gelince görünür)
  final bool? lastWeek; // haftalık rozette geçen haftanın sonucu (kazanıldı mı)
  final bool lastWeekMuaf; // geçen haftanın bütün günleri Muaf'tı (hedef 0: ne kazanıldı ne kaçırıldı)
  final String note; // yalnız Karne ekranında (Muaf notu); tebrik bildirimine girmez, [desc] girer
  final String? period; // haftalık / mübarek gün / dönüş rozetinde dönemin günü: her dönem ayrı duyurulur
  const KarneBadge(this.id, this.emoji, this.title, this.desc, this.value, this.target,
      {this.tiers, this.seasonal = false, this.lastWeek, this.lastWeekMuaf = false, this.note = '', this.period});

  /// Muaf vakitler yükümlülük dışıdır (kullanıcı kararı, 9 Ara 2026): hedeften düşer. Bütün günler Muaf'sa
  /// hedef 0 olur; rozet ne kazanılır ne kaçırılır, yerine "Muaf" notu gösterilir.
  bool get muaf => tiers == null && target <= 0;

  /// Ulaşılan seviye sayısı (seviyesiz rozette 0 ya da 1).
  int get level {
    final t = tiers;
    if (t == null) return !muaf && value >= target ? 1 : 0;
    return t.where((x) => value >= x).length;
  }

  bool get earned => level > 0;
  bool get maxed => tiers == null ? earned : level == tiers!.length;

  /// Bir sonraki hedef (seviyelide sıradaki seviye).
  int get nextTarget => tiers == null ? target : (maxed ? tiers!.last : tiers![level]);

  String get levelName => tiers == null || level == 0 ? '' : t('$level. durak', 'Stop $level');

  /// Rozet kaydı için anahtar: seviyeli rozette her seviye, dönemli rozette her dönem ayrı kazanılır.
  String get key => (tiers == null ? id : '$id:$level') + (period == null ? '' : '@$period');
}

/// Kişinin kendi kayıtlarından rozetleri hesaplar (aile verisi kullanılmaz).
class KarneBadges {
  final Map<String, Map<String, PrayerStatus>> data; // yyyy-MM-dd → vakit durumları
  final DateTime today;

  /// Kadında Cuma rozeti yoktur (Cuma namazı kadına farz değil).
  final bool female;

  KarneBadges(this.data, {DateTime? now, this.female = false})
      : today = DateTime((now ?? DateTime.now()).year, (now ?? DateTime.now()).month, (now ?? DateTime.now()).day);

  static final _f = DateFormat('yyyy-MM-dd');
  PrayerStatus _st(DateTime d, String k) => data[_f.format(d)]?[k] ?? PrayerStatus.none;
  bool _ok(DateTime d, String k) => _st(d, k) == PrayerStatus.prayed || _st(d, k) == PrayerStatus.excused;

  /// 5 vakti de Muaf olan gün: yükümlülük yok, ne tam ne eksik sayılır, rozet hedeflerinden düşer.
  /// Muaf vakit herkeste nötrdür (puan, tam gün, rozet hedefi; denetim 9 Ara, bulgu 1): cinsiyeti sonradan değişenin
  /// eski Muaf kayıtları da ne kılındı ne kılınmadı sayılır. Muaf notu ve görünümü yalnız kadın kayıtlıda ([female]).
  bool muafDay(DateTime d) => prayerKeys.every((k) => _st(d, k) == PrayerStatus.excused);

  /// Tam gün: Muaf olmayan (yükümlü olunan) vakitlerin hepsi kılındı ve en az biri kılındı.
  bool fullDay(DateTime d) => prayerKeys.every((k) => _ok(d, k)) && prayerKeys.any((k) => _st(d, k) == PrayerStatus.prayed);

  DateTime _ago(int i) => today.subtract(Duration(days: i));

  /// Tüm kayıtlardan birikimli sayılar (seri değil): kılınan vakit, tam gün, sabah, yatsı, Cuma.
  ({int vakit, int friday}) _totals() {
    var vakit = 0, friday = 0;
    data.forEach((key, m) {
      final d = DateTime.tryParse(key);
      if (d == null || d.isAfter(today)) return;
      vakit += prayerKeys.where((k) => m[k] == PrayerStatus.prayed).length;
      if (d.weekday == DateTime.friday && m['dhuhr'] == PrayerStatus.prayed) friday++;
    });
    return (vakit: vakit, friday: friday);
  }

  /// Yeniden Başlangıç: art arda en az 2 "Kılmadı günü"nden (hiç Kıldı yok, en az bir Kılmadı) sonraki ilk tam
  /// gün (en sonuncusu). Boş (işaretsiz) ve yalnız Muaf'lı günler arayı ne sayar ne böler: Muaf haftası ya da
  /// uygulamanın açılmadığı günler dönüş sayılmaz (kullanıcı kararı, 6 Ara 2026). Daha önce en az bir tam gün
  /// olmalı (yeni kullanıcının ilk günü dönüş sayılmaz).
  DateTime? _lastReturn() {
    final days = data.keys.map(DateTime.tryParse).whereType<DateTime>().toList()..sort();
    if (days.isEmpty) return null;
    DateTime? last;
    var hadFull = false, broken = false, gap = 0;
    for (var d = days.first; !d.isAfter(today); d = DateTime(d.year, d.month, d.day + 1)) {
      final m = data[_f.format(d)] ?? const {};
      final prayed = prayerKeys.any((k) => m[k] == PrayerStatus.prayed);
      final missed = !prayed && m.values.any((s) => s == PrayerStatus.missed);
      if (fullDay(d)) {
        if (broken) last = d;
        hadFull = true;
        broken = false;
        gap = 0;
      } else if (prayed) {
        gap = 0;
      } else if (missed) {
        gap++;
        if (gap >= 2 && hadFull) broken = true;
      }
    }
    return last;
  }

  // Kadın kayıtlıda Muaf haftaları dönem rozetlerinde de (Üç Aylar) hesap dışı; Karne ekranıyla aynı kural
  (int prayed, int total) _score(DateTime from, DateTime to) => karneScore(data, [
        for (var d = from; !d.isAfter(to); d = d.add(const Duration(days: 1))) d
      ], now: today, muafWeeks: female ? karneMuafWeeks(data) : const {});

  DateTime? _latest(String key) {
    final list = DiniGunler.events.where((e) => e.gun.key == key && !e.date.isAfter(today)).toList();
    if (list.isEmpty) return null;
    final d = list.last.date;
    return today.difference(d).inDays <= 400 ? d : null;
  }

  /// Haftalık rozetler: [days] haftanın pazartesisinden sayılan günler. [prev] verilirse geçen haftanın sonucu eklenir.
  List<KarneBadge> _weekly(List<DateTime> days, {List<KarneBadge>? prev}) {
    final fajr = days.where((d) => _st(d, 'fajr') == PrayerStatus.prayed).length;
    final full = days.where(fullDay).length;
    // Muaf günler (sabah rozetinde sabahı Muaf olan günler) hedeften düşer
    // Kadın kayıtlıda Muaf haftası (içinde Muaf vakti olan hafta) tamamen hesap dışı: hedef 0 (12 Ara 2026)
    final muafWeek = female && days.any((d) => karneMuafDayOf(data[_f.format(d)]));
    final fajrGoal = muafWeek ? 0 : 7 - days.where((d) => _st(d, 'fajr') == PrayerStatus.excused).length;
    final fullGoal = muafWeek ? 0 : 7 - days.where(muafDay).length;
    bool? last(int i) => prev?[i].earned;
    bool lastMuaf(int i) => prev?[i].muaf ?? false;
    // Muaf yalnız kişinin ekranında: açıklama ([desc]) bildirime de girer, Muaf ve düşmüş hedef orada yazılmaz
    String note(int goal) => muafWeek
        ? t('🌙 Muaf haftası', '🌙 Excused week')
        : '';
    final p = _f.format(days.first);
    return [
      KarneBadge('week_fajr', '🌄', t('Sabah Namazı Serisi', 'Fajr Streak'),
          t('Pazartesiden pazara her gün sabah namazı', 'Fajr every day Monday to Sunday'),
          fajr, fajrGoal, lastWeek: last(0), lastWeekMuaf: lastMuaf(0), note: note(fajrGoal), period: p),
      KarneBadge('week_full', '🗓️', t('Namaz Serisi', 'Prayer Streak'),
          t('Pazartesiden pazara her gün 5 vakit', 'All 5 prayers every day Monday to Sunday'),
          full, fullGoal, lastWeek: last(1), lastWeekMuaf: lastMuaf(1), note: note(fullGoal), period: p),
    ];
  }

  List<KarneBadge> all() {
    // Haftalık rozetler pazartesi–pazar haftasını sayar, her pazartesi sıfırlanır.
    // Kandil ve bayram rozeti yalnız o hafta görünür.
    final weekStart = _ago(today.weekday - 1);
    final weekEnd = weekStart.add(const Duration(days: 6));
    final thisWeek = [for (var i = today.weekday - 1; i >= 0; i--) _ago(i)];
    final prevWeek = [for (var i = 0; i < 7; i++) weekStart.subtract(Duration(days: 7 - i))];

    final weekly = _weekly(thisWeek, prev: _weekly(prevWeek));
    final out = <KarneBadge>[];

    // ---- Mübarek gün rozetleri: yalnız o hafta (kandil, bayram) ya da o dönem (Ramazan, üç aylar) görünür ----
    final ram = _latest('ramazan');
    if (ram != null) {
      final bayram = DiniGunler.events
          .where((e) => e.gun.key == 'ramazan_bayrami' && e.date.isAfter(ram))
          .map((e) => e.date)
          .firstOrNull;
      final end0 = (bayram ?? ram.add(const Duration(days: 30))).subtract(const Duration(days: 1));
      if (!today.isAfter(end0)) {
        final total = today.difference(ram).inDays + 1;
        // Kadın kayıtlıda Muaf haftasına düşen günler tamamen hesap dışı (haftalık ve Üç Aylar rozetiyle aynı kural,
        // 13 Ara 2026): ne sayılır ne hedefte kalır. Erkek kayıtlıda Muaf olmaz; yine de Muaf günü hedeften düşer.
        final mw = female ? karneMuafWeeks(data) : const <String>{};
        bool outOf(DateTime d) => mw.contains(karneWeekKey(d));
        var full = 0, muaf = 0, skipped = 0;
        for (var d = ram; !d.isAfter(end0); d = d.add(const Duration(days: 1))) {
          if (outOf(d)) {
            skipped++;
            continue;
          }
          if (d.isAfter(today)) continue;
          if (fullDay(d)) full++;
          if (muafDay(d)) muaf++;
        }
        final span = end0.difference(ram).inDays + 1;
        final days = span - skipped - muaf;
        out.add(KarneBadge('ramazan_${ram.year}', '🌙', t('Ramazan Rozeti', 'Ramadan Badge'),
            t('Ramazan boyunca her gün 5 vakit ($total/$span gün geçti)', 'All 5 prayers every day of Ramadan ($total/$span days passed)'),
            full, days, seasonal: true, note: female && outOf(today) ? t('🌙 Muaf haftası', '🌙 Excused week') : ''));
      }
    }
    // Kandil rozeti yalnız kandil günü ("Bugün") ve ertesi gün ("Dün … idi") görünür (kullanıcı kararı, 12 Ara 2026).
    // Kadın kayıtlıda kandilin düştüğü hafta Muaf haftasıysa rozet de hesap dışı (haftalık rozetlerle aynı kural).
    final kandils = DiniGunler.events
        .where((e) => kandilKeys.contains(e.gun.key) && (e.date == today || e.date == DateTime(today.year, today.month, today.day - 1)))
        .toList();
    if (kandils.isNotEmpty) {
      final k = kandils.last;
      final muafWeek = female && karneMuafWeeks(data).contains(karneWeekKey(k.date));
      final got = fullDay(k.date) ? 1 : 0;
      final goal = muafWeek || muafDay(k.date) ? 0 : 1;
      final when = k.date == today
          ? t('Bugün ${k.gun.nameTr}', 'Today: ${k.gun.nameEn}')
          : t('Dün ${k.gun.nameTr} idi', 'Yesterday: ${k.gun.nameEn}');
      out.add(KarneBadge('kandil', '🕯️', t('Kandil Gecesi', 'Kandil Night'), t('Kandil gününde 5 vakit (${k.gun.name})', 'All 5 prayers on the Kandil day (${k.gun.name})'), got, goal,
          seasonal: true, note: muafWeek ? t('🌙 Muaf haftası', '🌙 Excused week') : when, period: _f.format(k.date)));
    }
    final bayramlar = DiniGunler.events
        .where((e) => e.gun.bayram && !e.date.isAfter(weekEnd) && !e.date.add(Duration(days: e.gun.days - 1)).isBefore(weekStart))
        .toList();
    if (bayramlar.isNotEmpty) {
      final got = bayramlar.where((e) => !e.date.isAfter(today) && _st(e.date, 'fajr') == PrayerStatus.prayed).length;
      final goal = bayramlar.every((e) => _st(e.date, 'fajr') == PrayerStatus.excused) ? 0 : 1;
      out.add(KarneBadge('bayram', '🎉', t('Bayram Sabahı', 'Eid Morning'), t('Bayram günü sabah namazı', 'Fajr on the day of Eid'), got, goal,
          seasonal: true, period: _f.format(bayramlar.first.date)));
    }
    final uc = _latest('uc_aylar');
    if (uc != null) {
      final arefe = DiniGunler.events
          .where((e) => e.gun.key == 'ramazan_arefe' && e.date.isAfter(uc))
          .map((e) => e.date)
          .firstOrNull;
      final end0 = arefe ?? uc.add(const Duration(days: 88));
      if (!today.isAfter(end0)) {
        final (p, tot) = _score(uc, today);
        final pct = tot == 0 ? 0 : (p * 100 / tot).round();
        out.add(KarneBadge('uc_aylar_${uc.year}', '🌿', t('Üç Aylar Yolcusu', 'Three Holy Months Devotee'), t('Üç aylar boyunca başarı %90 ve üzeri', '90% or higher success during the three holy months'), pct, 90,
            seasonal: true, note: female && karneMuafWeeks(data).contains(karneWeekKey(today)) ? t('🌙 Muaf haftası', '🌙 Excused week') : ''));
      }
    }

    final n = _totals();
    final back = _lastReturn();
    out.addAll([
      ...weekly,
      KarneBadge('journey', '🧭', t('Yolculuk', 'Journey'), t('Kılınan vakit: 40 / 100 / 300 / 1000', 'Prayers performed: 40 / 100 / 300 / 1000'), n.vakit, 40,
          tiers: const [40, 100, 300, 1000]),
      if (!female)
        KarneBadge('friday', '🕌', t('Cuma', 'Friday Prayer'), t('Kılınan Cuma namazı: 4 / 12 / 52', 'Friday prayers performed: 4 / 12 / 52'), n.friday, 4,
            tiers: const [4, 12, 52]),
      KarneBadge('comeback', '🌱', t('Yeniden Başlangıç', 'Fresh Start'), t('Art arda 2 gün Kılmadı işaretinden sonraki ilk tam gün; her dönüşte hoş geldin', 'The first full day after marking Missed on 2 days in a row; welcomed every time you return'),
          back == null ? 0 : 1, 1, period: back == null ? null : _f.format(back)),
    ]);
    return out;
  }

}
