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

    test('günde 2 Muaf (yan yana olması gerekmez); hafta o gün dahil 7 gün', () {
      expect(Notifications.muafDay({}), isFalse);
      expect(Notifications.muafDay({'fajr': e, 'dhuhr': p, 'asr': m}), isFalse);
      expect(Notifications.muafDay({'fajr': e, 'asr': e}), isTrue);
      expect(Notifications.inMuafWeek(d4, d4), isTrue);
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 10), d4), isTrue); // 7. gün
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 11), d4), isFalse); // 8. gün
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 3), d4), isFalse);
      expect(Notifications.inMuafWeek(d4, null), isFalse);
    });

    test('eski sürümden kalan hafta 5 gün; yeni başlayan 7 gün; demoda işaretlenmez; bir kez', () async {
      SharedPreferences.setMockInitialValues({'muaf.start': '2026-12-04'});
      await AppSettings.init();
      await Notifications.markLegacyMuafWeek(demo: false);
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 8), d4), isTrue); // 5. gün
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 9), d4), isFalse); // 6. gün: eski hafta bitti
      final next = DateTime(2026, 12, 20);
      expect(Notifications.inMuafWeek(DateTime(2026, 12, 26), next), isTrue); // yeni hafta 7. gün
      await AppSettings.prefs.setString('muaf.start', '2026-12-20');
      await Notifications.markLegacyMuafWeek(demo: false); // ikinci açılış: yeniden işaretlemez
      expect(Notifications.muafDaysFor(next), 7);
      SharedPreferences.setMockInitialValues({'muaf.start': '2026-12-04'});
      await AppSettings.init();
      await Notifications.markLegacyMuafWeek(demo: true);
      expect(Notifications.muafDaysFor(d4), 7);
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init();
    });

    final d6 = DateTime(2026, 12, 6);
    ({DateTime? start, DateTime? broken, bool undo, Set<String> pre}) mark(
            DateTime? start, DateTime day, Map<String, PrayerStatus> before, Map<String, PrayerStatus> after,
            {DateTime? broken, DateTime? today, Set<String> pre = const {}}) =>
        Notifications.muafAfterMark(
            start: start, broken: broken, pre: pre, day: day, today: today ?? day, before: before, after: after);

    test('bugünün 2. elle Muaf\'ı haftayı başlatır; geçmiş güne konan başlatmaz, süren haftayı ileri almaz', () {
      expect(mark(null, d4, {'fajr': e}, {'fajr': e, 'dhuhr': e}).start, d4);
      expect(mark(null, d4, {}, {'fajr': e}).start, isNull); // tek Muaf
      expect(mark(null, d4, {'fajr': e}, {'fajr': e, 'dhuhr': e}, today: d6).start, isNull); // geçmiş gün
      expect(mark(d4, d6, {'fajr': e}, {'fajr': e, 'asr': e}).start, d4); // hafta sürüyor: başlangıç değişmez
      // Muaf'tan önce kılınmış vakitler haftanın başlamasını engellemez, başlar başlamaz da bozmaz
      final r = mark(null, d4, {'fajr': p, 'dhuhr': m, 'asr': e}, {'fajr': p, 'dhuhr': m, 'asr': e, 'maghrib': e});
      expect((r.start, r.broken), (d4, null));
      expect(r.pre, {'fajr', 'dhuhr'});
      // hangi vakitte olursa olsun: hafta başlamadan önce konmuş Kıldı'lar sayılmaz (akşam geç kayıt)
      final late = mark(null, d4, {'fajr': e, 'maghrib': p, 'isha': p}, {'fajr': e, 'dhuhr': e, 'maghrib': p, 'isha': p});
      expect((late.start, late.broken), (d4, null));
      expect(late.pre, {'maghrib', 'isha'});
    });

    test('başlangıç günü bugünse Muaf 2nin altına inince hafta geri alınır; geçmiş günde alınmaz', () {
      final r = mark(d4, d4, {'fajr': e, 'dhuhr': e}, {'fajr': e, 'dhuhr': n});
      expect((r.start, r.undo), (null, true));
      // bozulmuş haftada da başlangıç günü geri alınabilir
      expect(mark(d4, d4, {'fajr': e, 'dhuhr': e, 'asr': p, 'isha': p}, {'fajr': e, 'asr': p, 'isha': p}, broken: d4).undo, isTrue);
      // dünün (başlangıç günü) Muaf'ı bugün kaldırılır: hafta etkilenmez
      final past = mark(d4, d4, {'fajr': e, 'dhuhr': e}, {'fajr': e}, today: DateTime(2026, 12, 5));
      expect((past.start, past.undo), (d4, false));
      expect(mark(d4, DateTime(2026, 12, 5), {'fajr': e, 'dhuhr': e}, {'fajr': e}).undo, isFalse); // başlangıç günü değil
    });

    test('bugün 2 vakit Kıldı / Kılmadı haftayı bozar; tek işaret ve geçmiş güne konan bozmaz', () {
      expect(Notifications.muafBreaks({'fajr': p, 'dhuhr': m}), isTrue); // karışık
      expect(Notifications.muafBreaks({'fajr': p, 'dhuhr': e, 'asr': e}), isFalse);
      expect(Notifications.muafBreaks({'fajr': p, 'dhuhr': p, 'asr': e, 'maghrib': e}, skip: {'fajr', 'dhuhr'}), isFalse);
      expect(Notifications.muafBreaks({'fajr': p, 'dhuhr': p, 'asr': e, 'maghrib': e, 'isha': m}, skip: {'fajr', 'dhuhr'}), isFalse);
      expect(Notifications.muafBreaks({'fajr': p, 'dhuhr': e, 'asr': e, 'maghrib': p, 'isha': m}, skip: {'fajr'}), isTrue);
      expect(mark(d4, d6, {}, {'fajr': p}).broken, isNull); // tek Kıldı
      expect(mark(d4, d6, {'fajr': p}, {'fajr': p, 'dhuhr': m}).broken, d6);
      expect(mark(d4, d6, {'fajr': p}, {'fajr': p, 'dhuhr': m}).start, d4); // başlangıç kaydı durur
      // dünün sayfasına bugün konan 2 Kıldı: bozmaz
      expect(mark(d4, DateTime(2026, 12, 5), {'fajr': p}, {'fajr': p, 'dhuhr': p}, today: d6).broken, isNull);
      // başlangıç gününde hafta başlamadan önce konmuş Kıldı sayılmaz; sonra konanlar hangi vakitte olursa sayılır
      expect(mark(d4, d4, {'fajr': p, 'dhuhr': e, 'asr': e}, {'fajr': p, 'dhuhr': e, 'asr': e, 'maghrib': p}, pre: {'fajr'}).broken,
          isNull);
      expect(mark(d4, d4, {'dhuhr': e, 'asr': e, 'maghrib': p}, {'dhuhr': e, 'asr': e, 'maghrib': p, 'isha': m}).broken, d4);
      // önceden işaretli sabah hafta başladıktan sonra Kılmadı'ya çevrildi: artık sayılır, akşam Kıldı ile bozulur
      final re = mark(d4, d4, {'fajr': p, 'dhuhr': e, 'asr': e}, {'fajr': m, 'dhuhr': e, 'asr': e}, pre: {'fajr'});
      expect(re.broken, isNull);
      expect(re.pre, isEmpty);
      expect(mark(d4, d4, {'fajr': m, 'dhuhr': e, 'asr': e}, {'fajr': m, 'dhuhr': e, 'asr': e, 'maghrib': p}, pre: re.pre).broken, d4);
      // kaldırılıp yeniden konan sabah da sayılır; dokunulmayan önceden işaretli vakit sayılmaz
      final off =
          mark(d4, d4, {'fajr': p, 'isha': m, 'dhuhr': e, 'asr': e}, {'isha': m, 'dhuhr': e, 'asr': e}, pre: {'fajr', 'isha'});
      expect(off.pre, {'isha'});
      expect(mark(d4, d4, {'isha': m, 'dhuhr': e, 'asr': e}, {'fajr': p, 'isha': m, 'dhuhr': e, 'asr': e}, pre: off.pre).broken, isNull);
      expect(mark(d4, d4, {'fajr': p, 'isha': m, 'dhuhr': e, 'asr': e}, {'fajr': p, 'isha': m, 'dhuhr': e, 'asr': e, 'maghrib': p},
              pre: off.pre).broken, d4);
      // öğle + ikindi Muaf'tan sonra sabaha ve akşama Kıldı: bozulur (sabah ilk Muaf'tan önce olsa da)
      expect(mark(d4, d4, {'dhuhr': e, 'asr': e, 'maghrib': p}, {'fajr': p, 'dhuhr': e, 'asr': e, 'maghrib': p}).broken, d4);
    });

    test('kaçırılan otomatik Muaf günleri: en çok 2 gün geri, hafta içi, bozulduğu günden önce; bugün yalnız sürerken', () {
      final st = DateTime(2026, 12, 4);
      // hafta sürüyor: önceki 2 gün ve bugün
      expect(Notifications.muafFillDays(start: st, broken: null, now: DateTime(2026, 12, 8, 10)),
          [DateTime(2026, 12, 6), DateTime(2026, 12, 7), DateTime(2026, 12, 8)]);
      // hafta 10'unda bitti (7 gün), 12'sinde açıldı: yalnız haftanın son günü (10); 11 ve 12 hafta dışı
      expect(Notifications.muafFillDays(start: st, broken: null, now: DateTime(2026, 12, 12)), [DateTime(2026, 12, 10)]);
      // 7'sinde bozuldu: yalnız 6; bugün ve bozulma günü yazılmaz
      expect(Notifications.muafFillDays(start: st, broken: DateTime(2026, 12, 7), now: DateTime(2026, 12, 8)), [DateTime(2026, 12, 6)]);
      // başlangıç günü bugün
      expect(Notifications.muafFillDays(start: st, broken: null, now: DateTime(2026, 12, 4)), [st]);
      expect(Notifications.muafFillDays(start: null, broken: null, now: st), isEmpty);
    });

    test('bozulma gününde ilk Kıldı/Kılmadı sonrası otomatik Muaf\'lar sıfırlanır; öncekiler ve elle konanlar kalır', () {
      const date = '2026-12-11';
      final day = {'fajr': e, 'dhuhr': p, 'asr': m, 'maghrib': e, 'isha': e};
      final auto = {'$date|fajr', '$date|maghrib', '$date|isha'};
      expect(Notifications.breakResetKeys(date, day, auto), ['maghrib', 'isha']);
      // elle konan Muaf (otomatik değil) kalır
      expect(Notifications.breakResetKeys(date, day, {'$date|fajr', '$date|maghrib'}), ['maghrib']);
      // Kıldı/Kılmadı yoksa hiçbiri
      expect(Notifications.breakResetKeys(date, {'fajr': e, 'isha': e}, auto), isEmpty);
    });

    test('Karne: kayıtlı haftanın geçmiş günlerindeki boş vakitler nötr; bozulma günü, bugün ve başlangıçta ilk Muaf öncesi dolmaz', () {
      final st = DateTime(2026, 12, 4);
      final data = {
        '2026-12-04': {'fajr': p, 'dhuhr': e, 'asr': e}, // başlangıç: sabah Kıldı, öğle+ikindi Muaf; akşam, yatsı boş
        '2026-12-06': {'fajr': p}, // boş vakitler dolar, Kıldı kalır
      };
      final out = Notifications.muafFillForKarne(data, start: st, broken: DateTime(2026, 12, 7), today: DateTime(2026, 12, 8, 9));
      expect(out['2026-12-04'], {'fajr': p, 'dhuhr': e, 'asr': e, 'maghrib': e, 'isha': e});
      expect(out['2026-12-05'], {for (final k in prayerKeys) k: e}); // hiç kaydı olmayan gün
      expect(out['2026-12-06']!['fajr'], p);
      expect(out['2026-12-06']!['isha'], e);
      expect(out.containsKey('2026-12-07'), isFalse); // bozulma günü dolmaz
      expect(data.containsKey('2026-12-05'), isFalse); // asıl veri değişmez
      // bugün dolmaz (bugünü muafToday yönetir)
      final o2 = Notifications.muafFillForKarne({}, start: st, broken: null, today: DateTime(2026, 12, 6, 9));
      expect(o2.keys, ['2026-12-05']); // başlangıç gününde Muaf kalmadıysa o gün dolmaz (12 Ara 2026)
      expect(Notifications.muafFillForKarne(data, start: null, broken: null, today: st), same(data));
    });

    test('bozulma aynı gün geri alınabilir, gün geçince kesinleşir; bozulan hafta 2 Muaf ile bugünden yeniden başlar', () {
      // dokunma döngüsü: Kıldı → Kılmadı → Muaf; 2'nin altına inince hafta sürer
      expect(mark(d4, d6, {'fajr': p, 'dhuhr': m}, {'fajr': p, 'dhuhr': e}, broken: d6).broken, isNull);
      expect(mark(d4, d6, {'fajr': p, 'dhuhr': p}, {'fajr': p, 'dhuhr': m}, broken: d6).broken, d6);
      // dün bozuldu: bugün işaret kaldırmak ya da eklemek geri getirmez
      final d7 = DateTime(2026, 12, 7);
      expect(mark(d4, d7, {'fajr': p}, {}, broken: d6).broken, d6);
      expect(mark(d4, d7, {}, {'fajr': p}, broken: d6).broken, d6);
      // bozulan haftada bugün 2 elle Muaf: yeni hafta bugünden
      final again = mark(d4, d7, {'fajr': e}, {'fajr': e, 'dhuhr': e}, broken: d6);
      expect((again.start, again.broken), (d7, null));
      final sameDay = mark(d4, d6, {'fajr': p, 'dhuhr': p, 'asr': e}, {'fajr': p, 'dhuhr': p, 'asr': e, 'maghrib': e}, broken: d6);
      expect((sameDay.start, sameDay.broken), (d6, null));
      expect(sameDay.pre, {'fajr', 'dhuhr'});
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
      // Başlangıç gününde hiç Muaf kalmadıysa o güne yazılmaz (12 Ara 2026)
      expect(Notifications.autoMuafKeys({'fajr': p}, startDay: true, arrived: all), isEmpty);
      expect(Notifications.autoMuafKeys({}, startDay: true, arrived: all), isEmpty);
    });

    test('bekleyen bozulma: işaretin gününe göre karar; önceden işaretliler ve bitmiş hafta sayılmaz', () {
      final s0 = DateTime(2026, 12, 4), d5 = DateTime(2026, 12, 5);
      bool holds(DateTime day, Map<String, PrayerStatus> marks, {DateTime? broken, Set<String> pre = const {}}) =>
          Notifications.pendingBreakHolds(start: s0, broken: broken, pre: pre, day: day, marks: marks);
      expect(holds(d5, {'fajr': p, 'dhuhr': m}), isTrue);
      expect(holds(d5, {'fajr': p, 'dhuhr': e}), isFalse); // 1 dk içinde Muaf'a çevrildi
      expect(holds(s0, {'fajr': p, 'dhuhr': p, 'asr': e, 'maghrib': e}, pre: {'fajr', 'dhuhr'}), isFalse);
      expect(holds(d5, {'fajr': p, 'dhuhr': m}, broken: d5), isFalse); // zaten bozulmuş
      expect(holds(DateTime(2026, 12, 11), {'fajr': p, 'dhuhr': m}), isFalse); // hafta bitti (7 gün)
      expect(Notifications.pendingBreakHolds(start: null, broken: null, pre: const {}, day: d5, marks: {'fajr': p, 'dhuhr': m}), isFalse);
    });

    test('geri alınıp yeniden başlayan hafta: başlangıç döner, ekran sayacı her değişimde artar', () async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init();
      final now = DateTime.now();
      final day = DateTime(now.year, now.month, now.day);
      final e0 = Notifications.muafEpoch;
      expect((await Notifications.onManualMark(day, {'fajr': e}, {'fajr': e, 'dhuhr': e})).changed, isTrue);
      expect(Notifications.muafStart(), day);
      final undo = await Notifications.onManualMark(day, {'fajr': e, 'dhuhr': e}, {'fajr': e});
      expect(undo.undoFrom, Notifications.dateKey(day));
      expect(Notifications.muafStart(), isNull);
      await Notifications.onManualMark(day, {'fajr': e}, {'fajr': e, 'dhuhr': e});
      expect(Notifications.muafStart(), day);
      expect(Notifications.muafEpoch, e0 + 3);
      // Değişmeyen işaret sayacı artırmaz
      await Notifications.onManualMark(day, {'fajr': e, 'dhuhr': e}, {'fajr': e, 'dhuhr': e, 'asr': p});
      expect(Notifications.muafEpoch, e0 + 3);
    });

    test('geri alma: önceki haftanınkiler kalır, diğerleri yazılabilir günde Bekliyor\'a döner', () {
      MuafUndo u(String date, {bool writable = true, PrayerStatus? status = e}) =>
          Notifications.muafUndoFor(date, from: '2026-12-04', writable: writable, status: status);
      expect(u('2026-12-03'), MuafUndo.skip); // önceki haftanın otomatik Muaf'ı
      expect(u('2026-12-04'), MuafUndo.reset);
      expect(u('2026-12-04', writable: false), MuafUndo.unmark); // sunucu kabul etmez: yalnız kayıt silinir
      expect(u('2026-12-04', status: p), MuafUndo.unmark); // kullanıcı değiştirmiş
      expect(u('2026-12-04', status: null), MuafUndo.unmark);
    });

    test('telefonda: 2 Kıldı / Kılmadı haftayı bozar, işaret geri alınınca sürer, 2 Muaf ile bugünden yeniden başlar', () async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init();
      final now = DateTime.now();
      final today = DateTime(now.year, now.month, now.day), yest = DateTime(now.year, now.month, now.day - 1);
      SharedPreferences.setMockInitialValues({'muaf.start': Notifications.dateKey(yest)});
      await AppSettings.init();
      expect(Notifications.muafStart(), yest);
      final e0 = Notifications.muafEpoch;
      // dünün sayfasına 2 Kıldı: sayılmaz
      expect((await Notifications.onManualMark(yest, {'fajr': p}, {'fajr': p, 'dhuhr': p})).changed, isFalse);
      // bugün tek Kıldı: sürer; ikincisi (Kılmadı) bozar
      expect((await Notifications.onManualMark(today, {}, {'fajr': p})).changed, isFalse);
      expect(Notifications.muafAhead(), isTrue);
      final broke = await Notifications.onManualMark(today, {'fajr': p}, {'fajr': p, 'dhuhr': m});
      // Bozulma 1 dk bekler (12 Ara 2026): bu sırada hafta sürer
      expect((broke.changed, broke.undoFrom, broke.pendingBreak), (false, null, true));
      expect(Notifications.muafStart(), yest);
      expect(Notifications.breakPending()?.day, today);
      // 1 dk dolunca işaretler hâlâ bozuyor: hafta bozulur
      expect(await Notifications.resolvePendingBreak(today, {'fajr': p, 'dhuhr': m}), isTrue);
      expect(Notifications.breakPending(), isNull);
      expect(Notifications.muafEpoch, e0); // bozulma "otomatik yazıldı" listesini sıfırlamaz
      expect(Notifications.muafStart(), isNull);
      expect(Notifications.muafAhead(), isFalse);
      expect(Notifications.muafState(), (start: Notifications.dateKey(yest), broken: Notifications.dateKey(today), pre: null));
      // ikinci işaret Muaf'a çevrildi: hafta sürer
      expect((await Notifications.onManualMark(today, {'fajr': p, 'dhuhr': m}, {'fajr': p, 'dhuhr': e})).changed, isTrue);
      expect(Notifications.muafStart(), yest);
      // bozacak işaret 1 dk içinde Muaf'a çevrildi: hafta hiç bozulmaz
      expect((await Notifications.onManualMark(today, {'fajr': p, 'dhuhr': e}, {'fajr': p, 'dhuhr': p})).pendingBreak, isTrue);
      expect(Notifications.muafStart(), yest);
      expect(await Notifications.resolvePendingBreak(today, {'fajr': p, 'dhuhr': e}), isFalse);
      expect(Notifications.muafStart(), yest);
      // yeniden bozulur, sonra bugün 2 elle Muaf: hafta bugünden başlar
      await Notifications.onManualMark(today, {'fajr': p, 'dhuhr': e}, {'fajr': p, 'dhuhr': p});
      expect(await Notifications.resolvePendingBreak(today, {'fajr': p, 'dhuhr': p}), isTrue);
      expect(Notifications.muafStart(), isNull);
      await Notifications.onManualMark(today, {'fajr': p, 'dhuhr': p, 'asr': e}, {'fajr': p, 'dhuhr': p, 'asr': e, 'maghrib': e});
      expect(Notifications.muafStart(), today);
      // bozan 2 Kıldı yeni haftadan önce kondu: sayılmaz; yeni haftada tek Kılmadı bozmaz
      expect(Notifications.muafState().pre, 'fajr,dhuhr');
      final all4 = {'fajr': p, 'dhuhr': p, 'asr': e, 'maghrib': e};
      expect((await Notifications.onManualMark(today, all4, {...all4, 'isha': m})).changed, isFalse);
      expect(Notifications.muafStart(), today);
    });

    test('sunucudaki durum telefona yazılır: başka telefonda başlayan, bozulan ve geri alınan hafta', () async {
      SharedPreferences.setMockInitialValues({});
      await AppSettings.init();
      final now = DateTime(2026, 12, 6);
      final e0 = Notifications.muafEpoch;
      expect(await Notifications.applyServerState(null, null, null), isFalse);
      expect(await Notifications.applyServerState('2026-12-04', null, 'fajr'), isTrue);
      expect(Notifications.muafStart(now), d4);
      expect(Notifications.muafEpoch, e0 + 1);
      expect(await Notifications.applyServerState('2026-12-04', null, 'fajr'), isFalse); // aynı durum
      // başka telefonda bozuldu: hafta sürmez, başlangıç değişmediği için ekran sayacı artmaz
      expect(await Notifications.applyServerState('2026-12-04', '2026-12-05', 'fajr'), isTrue);
      expect(Notifications.muafStart(now), isNull);
      expect(Notifications.muafEpoch, e0 + 1);
      expect(Notifications.muafState(), (start: '2026-12-04', broken: '2026-12-05', pre: 'fajr'));
      // başka telefonda yeniden başladı
      expect(await Notifications.applyServerState('2026-12-06', null, null), isTrue);
      expect(Notifications.muafStart(now), DateTime(2026, 12, 6));
      // başka telefonda geri alındı
      expect(await Notifications.applyServerState(null, null, null), isTrue);
      expect(Notifications.muafStart(now), isNull);
      expect(Notifications.muafState(), (start: null, broken: null, pre: null));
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
