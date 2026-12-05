import 'models.dart';

/// Çocuk karnesi: yıldız puanı (sunucudaki child_week_stars aynı kuralı uygular, geçiş 58). Karne ile aynı kural: muaf vakit kılınmış sayılır (puan kırmaz),
/// kılınmayan vakit yıldızı azaltmaz (ceza yok). Vaktinde kılma verisi sunucuda yok, o yüzden bonus yok.
const starsFullDayBonus = 1;

/// Bir günün yıldızı: kılınan vakit sayısı + (5 vaktin hepsi kılındı/muafsa ve en az biri kılındıysa) bonus.
int dayStars(Map<String, PrayerStatus>? day) {
  if (day == null) return 0;
  var prayed = 0, ok = 0;
  for (final k in prayerKeys) {
    final s = day[k] ?? PrayerStatus.none;
    if (s == PrayerStatus.prayed) prayed++;
    if (s == PrayerStatus.prayed || s == PrayerStatus.excused) ok++;
  }
  return prayed + (ok == prayerKeys.length && prayed > 0 ? starsFullDayBonus : 0);
}

/// Günlerin toplam yıldızı. [data]: yyyy-MM-dd → vakit durumları.
int totalStars(Map<String, Map<String, PrayerStatus>> data, Iterable<String> dayKeys) =>
    dayKeys.fold(0, (a, d) => a + dayStars(data[d]));

/// Çocuk üye mi: yalnız reisin seçtiği "15 yaş altı" simgesi (ünvan yetmez: yetişkin oğul/kız da olabilir).
bool isChildMember(String icon) => kidIcons.contains(icon);

/// 15 yaş altı çocuğun haftalık yıldız hedefi (haftada en çok 7 × 6 = 42; 21 ≈ günde 3 vakit).
const childWeeklyGoal = 21;

/// Muaf vakitler hedefi kırmaz: hedef, muaf olmayan vakit oranında düşer (35 vakitte [excused] muaf).
int childGoal(int excused) => (childWeeklyGoal * (35 - excused.clamp(0, 35)) / 35).ceil();

/// Ebeveyn karnesindeki çocuk kartının haftası (pazartesi). Kart pazar günü yatsıdan 1 saat sonra
/// o haftanın (pazartesi–pazar) verisiyle yenilenir ve bir sonraki pazar aynı saate kadar kalır.
/// [ishaOfLastSunday]: en son pazarın (bugün pazarsa bugünün) yatsı vakti, gün başından itibaren.
DateTime childCardWeek(DateTime now, Duration ishaOfLastSunday) {
  var sunday = lastSunday(now);
  if (now.isBefore(sunday.add(ishaOfLastSunday + const Duration(hours: 1)))) {
    sunday = DateTime(sunday.year, sunday.month, sunday.day - 7);
  }
  return DateTime(sunday.year, sunday.month, sunday.day - 6);
}

/// En son pazar (bugün pazarsa bugün): kartın yenilendiği gün, yatsı vakti bu gün için okunur.
DateTime lastSunday(DateTime now) => DateTime(now.year, now.month, now.day - now.weekday % 7);
