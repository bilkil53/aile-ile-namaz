import 'package:aile_ile_namaz/karne_stars.dart';
import 'package:aile_ile_namaz/models.dart';
import 'package:aile_ile_namaz/notifications.dart';
import 'package:flutter_test/flutter_test.dart';

Map<String, PrayerStatus> day(List<PrayerStatus> s) => {for (var i = 0; i < 5; i++) prayerKeys[i]: s[i]};

void main() {
  const p = PrayerStatus.prayed, x = PrayerStatus.excused, m = PrayerStatus.missed, n = PrayerStatus.none;

  test('kılınan vakit başına 1 yıldız, kılınmayan puan kırmaz', () {
    expect(dayStars(day([p, p, m, n, p])), 3);
    expect(dayStars(null), 0);
  });
  test('5 vakit tam: bonus', () {
    expect(dayStars(day([p, p, p, p, p])), 5 + starsFullDayBonus);
  });
  test('muaf vakit ceza değil: kılınanlar + muaf = tam gün bonusu, muaf yıldız vermez', () {
    expect(dayStars(day([p, p, x, x, p])), 3 + starsFullDayBonus);
    expect(dayStars(day([x, x, x, x, x])), 0);
  });
  test('toplam yıldız', () {
    final d = {'a': day([p, p, p, p, p]), 'b': day([p, m, m, m, m])};
    expect(totalStars(d, ['a', 'b', 'c']), 7);
  });
  test('çocuk üye: yalnız 15 yaş altı simgesi', () {
    for (final ic in kidIcons) {
      expect(isChildMember(ic), true);
    }
    expect(isChildMember('🧒'), false);
    expect(isChildMember('👦'), false);
    expect(isChildMember(girlScarf), false);
  });
  test('15 yaş altı simgelerinde cinsiyet: kız simgelerinde Muaf açık, erkekte kapalı', () {
    expect(genderOfIcon(kidBoy), 'm');
    expect(genderOfIcon(kidGirl), 'f');
    expect(genderOfIcon(kidGirlScarf), 'f');
  });
  group('çocuk kartının haftası (pazar yatsı + 1 saat)', () {
    const isha = Duration(hours: 19, minutes: 30); // kart 20:30'da yenilenir
    final mon = DateTime(2026, 11, 30), sun = DateTime(2026, 12, 6), prevMon = DateTime(2026, 11, 23);
    test('pazar yatsıdan 1 saat sonra: biten hafta', () {
      expect(childCardWeek(DateTime(2026, 12, 6, 20, 30), isha), mon);
      expect(childCardWeek(DateTime(2026, 12, 6, 23, 59), isha), mon);
    });
    test('pazar yatsı + 1 saatten önce: bir önceki hafta', () {
      expect(childCardWeek(DateTime(2026, 12, 6, 20, 29), isha), prevMon);
      expect(childCardWeek(DateTime(2026, 12, 6, 8), isha), prevMon);
    });
    test('hafta içi: son pazarın haftası', () {
      expect(childCardWeek(DateTime(2026, 12, 7, 0, 1), isha), mon);
      expect(childCardWeek(DateTime(2026, 12, 12, 23), isha), mon);
      expect(childCardWeek(DateTime(2026, 12, 3, 12), isha), prevMon);
    });
    test('son pazar', () {
      expect(lastSunday(DateTime(2026, 12, 6, 1)), sun);
      expect(lastSunday(DateTime(2026, 12, 12, 23)), sun);
    });
  });
  test('çocuk hedefi: muaf vakit oranında düşer', () {
    expect(childGoal(0), childWeeklyGoal);
    expect(childGoal(25), 6); // 10 vakit muaf değil: 21 × 10/35 = 6
    expect(childGoal(35), 0);
  });
  test('yaş kontrolü hatırlatması: bir sonraki 11 Ocak 20:00', () {
    expect(Notifications.kidAgeCheckAt(DateTime(2026, 12, 3)), DateTime(2027, 1, 11, 20));
    expect(Notifications.kidAgeCheckAt(DateTime(2027, 1, 11, 19)), DateTime(2027, 1, 11, 20));
    expect(Notifications.kidAgeCheckAt(DateTime(2027, 1, 11, 20)), DateTime(2028, 1, 11, 20));
  });
}
