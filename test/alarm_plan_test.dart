import 'package:aile_ile_namaz/lang.dart';
import 'package:aile_ile_namaz/models.dart';
import 'package:aile_ile_namaz/notifications.dart';
import 'package:aile_ile_namaz/prayer_times.dart';
import 'package:aile_ile_namaz/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('"Kıldın mı?" misafire işaretle demez, girişe çağırır (TR+EN)', () async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init();
    await Lang.set(AppLang.tr);
    expect(Notifications.followUpBody(guest: true), contains('Giriş yaparsan'));
    expect(Notifications.followUpBody(guest: true), isNot(contains('"Kıldı" diye işaretle')));
    expect(Notifications.followUpBody(guest: false), contains('"Kıldı" diye işaretle'));
    await Lang.set(AppLang.en);
    expect(Notifications.followUpBody(guest: true), contains('Sign in'));
    expect(Notifications.followUpBody(guest: false), contains('mark it as prayed'));
    await Lang.set(AppLang.system);
  });

  group('Muaf haftası', () {
    const e = PrayerStatus.excused, p = PrayerStatus.prayed, m = PrayerStatus.missed, n = PrayerStatus.none;
    final d4 = DateTime(2026, 12, 4);

    test('günde 2 Muaf (yan yana olması gerekmez); hafta o gün + 7 gün', () {
      expect(Notifications.muafDay({}), isFalse);
      expect(Notifications.muafDay({'fajr': e, 'dhuhr': p, 'asr': m}), isFalse);
      expect(Notifications.muafDay({'fajr': e, 'asr': e}), isTrue);
      expect(Notifications.inMuafWeek(d4, d4), isTrue);
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 11), d4), isTrue); // 7. gün
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 12), d4), isFalse); // 8. gün
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 3), d4), isFalse);
      expect(Notifications.inMuafWeek(d4, null), isFalse);
    });

    ({DateTime? start, bool undo}) mark(
            DateTime? start, DateTime day, Map<String, PrayerStatus> before, Map<String, PrayerStatus> after) =>
        Notifications.muafAfterMark(start: start, day: day, before: before, after: after);

    test('2. elle Muaf haftayı başlatır; daha yeni gün başlangıcı ileri alır, eskisi almaz', () {
      expect(mark(null, d4, {'fajr': e}, {'fajr': e, 'dhuhr': e}).start, d4);
      final d6 = DateTime(2026, 12, 6);
      expect(mark(d4, d6, {'fajr': e}, {'fajr': e, 'asr': e}).start, d6);
      expect(mark(d6, d4, {'fajr': e}, {'fajr': e, 'asr': e}).start, d6);
      expect(mark(null, d4, {}, {'fajr': e}).start, isNull); // tek Muaf
      expect(mark(d4, DateTime(2026, 12, 6), {}, {'fajr': p}).start, d4); // Kıldı haftayı bitirmez
    });

    test('başlangıç gününde Muaf 2nin altına inerse hafta biter ve geri alınır', () {
      final r = mark(d4, d4, {'fajr': e, 'dhuhr': e}, {'fajr': e, 'dhuhr': n});
      expect((r.start, r.undo), (null, true));
      expect(mark(d4, DateTime(2026, 12, 5), {'fajr': e, 'dhuhr': e}, {'fajr': e}).undo, isFalse); // başka gün
    });

    test('otomatik Muaf: hafta içinde en son elle işaret Kıldı/Kılmadı ise durur', () {
      bool stopped(Map<String, Map<String, PrayerStatus>> data, DateTime today) =>
          Notifications.muafStoppedOn(today, d4, (d) => data[d] ?? {});
      final start = {'2026-12-04': {'fajr': e, 'dhuhr': e}};
      expect(stopped(start, DateTime(2026, 12, 6)), isFalse);
      // Kıldı → Kılmadı → Muaf döngüsünün sonu Muaf: durdurmaz
      expect(stopped({...start, '2026-12-06': {'fajr': e}}, DateTime(2026, 12, 6)), isFalse);
      // başlangıç gününde Muaf'lardan önceki vakte sonradan Kıldı: durdurmaz
      expect(stopped({'2026-12-04': {'fajr': p, 'dhuhr': e, 'asr': e}}, d4), isFalse);
      // 3. gün Kıldı: durur; sonra elle Muaf: yeniden başlar
      expect(stopped({...start, '2026-12-06': {'fajr': p}}, DateTime(2026, 12, 7)), isTrue);
      expect(stopped({...start, '2026-12-06': {'fajr': m}}, DateTime(2026, 12, 6)), isTrue);
      expect(stopped({...start, '2026-12-06': {'fajr': p, 'dhuhr': e}}, DateTime(2026, 12, 6)), isFalse);
      expect(stopped({...start, '2026-12-06': {'fajr': p}, '2026-12-07': {'asr': e}}, DateTime(2026, 12, 7)), isFalse);
    });

    test('otomatik yazılan Muaf elle sayılmaz; kullanıcı dokununca sayılır', () {
      final data = {'2026-12-05': {'fajr': e, 'dhuhr': e, 'asr': p}};
      final auto = {'2026-12-05|fajr', '2026-12-05|dhuhr'};
      expect(Notifications.manualDays((d) => data[d] ?? {}, auto)('2026-12-05'), {'asr': p});
      expect(Notifications.muafDay(Notifications.manualDays((d) => data[d] ?? {}, {'2026-12-05|fajr'})('2026-12-05')), isFalse);
      expect(Notifications.muafDay(Notifications.manualDays((d) => data[d] ?? {}, {})('2026-12-05')), isTrue);
    });

    test('yazılacak vakitler: vakti girmiş boşlar; başlangıç gününde ilk Muaftan öncekiler hariç', () {
      bool all(String _) => true;
      expect(Notifications.autoMuafKeys({'dhuhr': e, 'maghrib': e}, startDay: true, arrived: all), ['asr', 'isha']);
      expect(Notifications.autoMuafKeys({'dhuhr': e, 'asr': e}, startDay: false, arrived: all), ['fajr', 'maghrib', 'isha']);
      expect(Notifications.autoMuafKeys({'fajr': p}, startDay: false, arrived: (k) => k != 'isha'), ['dhuhr', 'asr', 'maghrib']);
    });
  });

  test('Yeniden kurarken yalnızca hatırlatma kimlikleri iptal edilir', () {
    for (final id in [1, 50, 99, 100, 109, 199, 200, 249, 300, 345, 399]) {
      expect(Notifications.isManagedId(id), isTrue, reason: '$id');
    }
    // 900: "5 vaktin hepsini kıldın"; 9100+: rozet; 0 / büyük sayılar: aile bildirimi; 250–299 ayrılmış değil
    for (final id in [0, 250, 299, 400, 900, 9100, 123456]) {
      expect(Notifications.isManagedId(id), isFalse, reason: '$id');
    }
  });

  test('"Kıldın mı?" kimlikleri 10 günlük pencerede çakışmaz ve yönetilen aralıktadır', () {
    final ids = <int>{};
    for (var d = 0; d < 10; d++) {
      for (var i = 0; i < 5; i++) {
        final id = Notifications.followUpId(DateTime(2026, 12, 28).add(Duration(days: d)), i); // yıl sonu dahil
        expect(Notifications.isManagedId(id), isTrue, reason: '$id');
        ids.add(id);
      }
    }
    expect(ids.length, 50);
  });

  test('Vakit saati doğrulaması: bozuk değer alarm planına girmez', () {
    for (final v in ['05:12', '00:00', '23:59', '12:30']) {
      expect(DayTimes.validTime(v), isTrue, reason: v);
    }
    for (final v in ['', '5:12', '24:00', '12:60', '12:3', 'ab:cd', '05:12 (+03)', '0512']) {
      expect(DayTimes.validTime(v), isFalse, reason: v);
    }
    DayTimes d(String imsak) => DayTimes(
        date: DateTime(2026, 11, 11), imsak: imsak, gunes: '07:10', ogle: '12:50', ikindi: '15:30', aksam: '17:50', yatsi: '19:10', fromDiyanet: true);
    expect(d('05:40').isValid, isTrue);
    expect(d('xx').isValid, isFalse);
  });
}
