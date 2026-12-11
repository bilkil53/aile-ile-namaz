import 'models.dart';

/// Çocuk karnesi yıldızı sunucuda hesaplanır (child_week_stars). Kişinin kendi Karne'sinde Muaf yükümlülük dışıdır
/// (bkz. karne_badges.dart); eski istemci yıldız hesabı (dayStars) kullanılmadığı için kaldırıldı (9 Ara 2026).

/// Çocuk üye mi: yalnız reisin seçtiği "15 yaş altı" simgesi (ünvan yetmez: yetişkin oğul/kız da olabilir).
bool isChildMember(String icon) => kidIcons.contains(icon);

/// 15 yaş altı çocuğun haftalık yıldız hedefi (haftada en çok 7 × 6 = 42; 21 ≈ günde 3 vakit).
const childWeeklyGoal = 21;

/// Çocuk kartı hedefi (kullanıcı kararı, 9 Ara 2026; sunucu geçiş 71): haftada işaretlenen vakitlerin (Kıldı +
/// Kılmadı) en az %60'ı Kıldı ve en az 2 gün işaret. Muaf ebeveyne gösterilmez: işaretsiz vakit gibi hiç sayılmaz,
/// Muaf'lı haftada da hedef ulaşılabilir kalır. Sunucuda 71 yoksa eski sabit [childWeeklyGoal] yıldız hedefi.
const childGoalPct = 60;
const childGoalMinDays = 2;

bool childGoalMet({required int prayed, required int marked, required int days}) =>
    days >= childGoalMinDays && marked > 0 && prayed * 100 >= childGoalPct * marked;

/// Kılınan oranı (yüzde, aşağı yuvarlanır); işaret yoksa 0.
int childPct(int prayed, int marked) => marked == 0 ? 0 : prayed * 100 ~/ marked;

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
