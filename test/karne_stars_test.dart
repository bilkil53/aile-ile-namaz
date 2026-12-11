import 'package:aile_ile_namaz/karne_stars.dart';
import 'package:aile_ile_namaz/models.dart';
import 'package:aile_ile_namaz/notifications.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('çocuk kartı hedefi: işaretli vakitlerin %60ı Kıldı, en az 2 gün; Muaf/boş sayılmaz', () {
    // Muaf'lı hafta: Pzt 1 Kıldı (+4 Muaf), Salı-Cuma Muaf, Cmt 1 Kıldı (+4 Muaf), Pzr 5 Kıldı → 7/7, 3 gün
    expect(childGoalMet(prayed: 7, marked: 7, days: 3), isTrue);
    // 5 gün Muaf + 2 tam gün
    expect(childGoalMet(prayed: 10, marked: 10, days: 2), isTrue);
    // tek gün yetmez
    expect(childGoalMet(prayed: 5, marked: 5, days: 1), isFalse);
    // %60 sınırı: 6/10 olur, 5/10 olmaz
    expect(childGoalMet(prayed: 6, marked: 10, days: 3), isTrue);
    expect(childGoalMet(prayed: 5, marked: 10, days: 3), isFalse);
    expect(childGoalMet(prayed: 0, marked: 0, days: 0), isFalse);
    expect(childPct(2, 3), 66);
    expect(childPct(0, 0), 0);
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
  test('yaş kontrolü hatırlatması: bir sonraki 11 Ocak 20:00', () {
    expect(Notifications.kidAgeCheckAt(DateTime(2026, 12, 3)), DateTime(2027, 1, 11, 20));
    expect(Notifications.kidAgeCheckAt(DateTime(2027, 1, 11, 19)), DateTime(2027, 1, 11, 20));
    expect(Notifications.kidAgeCheckAt(DateTime(2027, 1, 11, 20)), DateTime(2028, 1, 11, 20));
  });
}
