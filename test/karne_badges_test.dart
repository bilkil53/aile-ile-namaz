import 'package:aile_ile_namaz/dini_gunler.dart';
import 'package:aile_ile_namaz/karne_badges.dart';
import 'package:aile_ile_namaz/models.dart';
import 'package:flutter_test/flutter_test.dart';

/// Haftalık rozetler pazartesi–pazar sayılır; Namaz Yolculuğu rozetleri birikimle gelir (seri ve sıfırlama yok);
/// mübarek gün rozetleri yalnız o hafta/dönem görünür.
void main() {
  String k(DateTime d) =>
      '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
  Map<String, PrayerStatus> all(PrayerStatus s) => {for (final p in prayerKeys) p: s};
  DiniGun gun(String key) => diniGunler.firstWhere((g) => g.key == key);
  KarneBadge b(List<KarneBadge> l, String id) => l.firstWhere((x) => x.id == id);

  // 7 Aralık 2026 pazartesi, 13 Aralık 2026 pazar.
  final mon = DateTime(2026, 12, 7);
  final sun = DateTime(2026, 12, 13);
  final fullPrevWeek = {for (var i = 1; i <= 7; i++) k(mon.subtract(Duration(days: i))): all(PrayerStatus.prayed)};

  setUp(() => DiniGunler.setEventsForTest([]));

  test('Pazartesi haftalık rozetler sıfırdan başlar (geçen hafta tam olsa da)', () {
    final l = KarneBadges(fullPrevWeek, now: mon).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(l, id).earned, isFalse, reason: id);
    }
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(l, id).lastWeek, isTrue, reason: 'geçen hafta $id');
    }
    // Yolculuk sıfırlanmaz: geçen haftanın 7 tam günü sayılır
    expect(b(l, 'journey').value, 35);
    expect(b(l, 'journey').lastWeek, isNull);
    expect(l.any((x) => x.id == 'week_star'), isFalse); // Namaz Serisi ile aynı veri, kaldırıldı
  });

  test('Pazar, 7 gün tam: iki haftalık seri kazanılır', () {
    final data = {for (var i = 0; i < 7; i++) k(mon.add(Duration(days: i))): all(PrayerStatus.prayed)};
    final l = KarneBadges(data, now: sun).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(l, id).earned, isTrue, reason: id);
    }
  });

  test('Yolculuk birikimlidir: aralıklı günler de sayılır, seri gerekmez', () {
    // 10 tam gün, aralarında birer boş gün (hiç üst üste değil)
    final data = {for (var i = 0; i < 10; i++) k(sun.subtract(Duration(days: 2 * i))): all(PrayerStatus.prayed)};
    final l = KarneBadges(data, now: sun).all();
    expect(b(l, 'journey').value, 50);
    expect(b(l, 'journey').level, 1);
    expect(b(l, 'journey').nextTarget, 100);
    // Her veri tek yerde: vakit ve tam gün sayımları ayrı rozetlerde tekrar işlenmez, kaza yalnız kartta
    for (final id in ['streak', 'fajr40', 'isha', 'fivefive', 'fajr_week', 'full_days', 'fajr_friend', 'isha_friend', 'kaza', 'kaza_done']) {
      expect(l.any((x) => x.id == id), isFalse, reason: id);
    }
  });

  test('Muaf vakit yolculuğu azaltmaz, tam günü bozmaz', () {
    final day = all(PrayerStatus.prayed)..['asr'] = PrayerStatus.excused;
    final l = KarneBadges({k(sun): day}, now: sun).all();
    expect(b(l, 'journey').value, 4);
    expect(b(l, 'week_full').value, 1);
  });

  test('Muaf haftası (kadın kayıtlı): içinde Muaf olan hafta tamamen hesap dışı; erkek kayıtlıda Muaf gün hedeften düşer', () {
    final data = {
      for (var i = 0; i < 7; i++) k(mon.add(Duration(days: i))): all(i < 5 ? PrayerStatus.excused : PrayerStatus.prayed),
    };
    // 12 Ara 2026: kadın kayıtlıda hafta dışarı (hedef 0, ne kazanılır ne kaçırılır, '🌙 Muaf haftası')
    final l = KarneBadges(data, now: sun, female: true).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(l, id).target, 0, reason: id);
      expect(b(l, id).muaf, isTrue, reason: id);
      expect(b(l, id).note, contains('🌙'), reason: id);
    }
    // Tek bir Muaf vakti (yanlış dokunuş) haftayı dışarı almaz; günde 2 Muaf alır
    final one = {k(mon): all(PrayerStatus.prayed)..['asr'] = PrayerStatus.excused};
    expect(b(KarneBadges(one, now: sun, female: true).all(), 'week_full').muaf, isFalse);
    final two = {k(mon): all(PrayerStatus.prayed)..['asr'] = PrayerStatus.excused..['isha'] = PrayerStatus.excused};
    expect(b(KarneBadges(two, now: sun, female: true).all(), 'week_full').muaf, isTrue);
    expect(karneMuafWeeks(one), isEmpty);
    // Kadın kayıtlı olmayanda (eski Muaf kayıtları) eski kural: Muaf gün hedeften düşer, 2/2 kazanılır
    final lm = KarneBadges(data, now: sun).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(lm, id).target, 2, reason: id);
      expect(b(lm, id).earned, isTrue, reason: id);
    }
    // 4 Muaf + 1 boş vakit: tam gün değil, Muaf gün de değil (boş vakit yükümlülükte kalır)
    final half = all(PrayerStatus.excused)..['isha'] = PrayerStatus.none;
    final kb = KarneBadges({k(sun): half}, now: sun, female: true);
    expect(kb.fullDay(sun), isFalse);
    expect(kb.muafDay(sun), isFalse);
  });

  test('Bütün hafta Muaf: rozet ne kazanılır ne kaçırılır; geçen hafta Muaf görünür', () {
    final data = {for (var i = 0; i < 7; i++) k(mon.add(Duration(days: i))): all(PrayerStatus.excused)};
    final l = KarneBadges(data, now: sun, female: true).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(l, id).muaf, isTrue, reason: id);
      expect(b(l, id).earned, isFalse, reason: id);
    }
    final next = KarneBadges(data, now: sun.add(const Duration(days: 1)), female: true).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(next, id).lastWeekMuaf, isTrue, reason: id);
      expect(b(next, id).muaf, isFalse, reason: 'bu hafta $id');
    }
    // Kadın kayıtlı olmayan (eski Muaf kayıtları kalmış): Muaf yine nötr (hedeften düşer), Muaf notu yok
    final male = KarneBadges(data, now: sun).all();
    for (final id in ['week_fajr', 'week_full']) {
      expect(b(male, id).target, 0, reason: id);
      expect(b(male, id).earned, isFalse, reason: id);
      expect(b(male, id).note, isEmpty, reason: id);
    }
    // 5 gün Muaf + 2 tam gün: kadın kayıtlı olmayan da 2/2 kazanır, ama not yok
    final mix = {for (var i = 0; i < 7; i++) k(mon.add(Duration(days: i))): all(i < 5 ? PrayerStatus.excused : PrayerStatus.prayed)};
    final m2 = KarneBadges(mix, now: sun).all();
    expect(b(m2, 'week_full').earned, isTrue);
    expect(b(m2, 'week_full').note, isEmpty);
    expect(b(KarneBadges(mix, now: sun, female: true).all(), 'week_full').note, isNotEmpty);
  });

  test('Karne puanı: Muaf haftaları (Pzt–Paz) hesap dışı', () {
    final prev = mon.subtract(const Duration(days: 7)); // 30 Kasım haftası: Muaf'sız, hepsi kılınmadı
    final data = {
      for (var i = 0; i < 7; i++) k(prev.add(Duration(days: i))): all(PrayerStatus.missed),
      k(mon): all(PrayerStatus.excused), // bu hafta pazartesi Muaf
      k(mon.add(const Duration(days: 1))): all(PrayerStatus.missed),
    };
    final days = [for (var i = 0; i < 14; i++) prev.add(Duration(days: i))];
    final weeks = karneMuafWeeks(data);
    expect(weeks, {karneWeekKey(mon)});
    expect(karneWeekKey(sun), karneWeekKey(mon));
    // Muaf haftası dışarı: yalnız geçen haftanın 35 vakti sayılır
    expect(karneScore(data, days, now: sun, muafWeeks: weeks), (0, 35));
    expect(karneScore(data, days, now: sun).$2, 35 + 30); // dışarı alınmazsa bu haftanın kılınmadıları da sayılır
  });

  test('Cuma toplamı üst üste olmasa da sayılır', () {
    // 11, 4 Aralık ve 20 Kasım 2026 Cuma; 27 Kasım boş
    final data = {for (final d in [DateTime(2026, 12, 11), DateTime(2026, 12, 4), DateTime(2026, 11, 20)]) k(d): {'dhuhr': PrayerStatus.prayed}};
    expect(b(KarneBadges(data, now: sun).all(), 'friday').value, 3);
  });

  test('Yeniden Başlangıç: art arda 2 Kılmadı gününden sonraki ilk tam gün', () {
    final d = <String, Map<String, PrayerStatus>>{
      k(DateTime(2026, 12, 1)): all(PrayerStatus.prayed),
      // 2–3 Aralık Kılmadı (ara), 4 Aralık boş (sayılmaz), 5 Aralık yarım gün, 6 Aralık tam gün = dönüş
      k(DateTime(2026, 12, 2)): all(PrayerStatus.missed),
      k(DateTime(2026, 12, 3)): {'fajr': PrayerStatus.missed},
      k(DateTime(2026, 12, 5)): {'fajr': PrayerStatus.prayed},
      k(DateTime(2026, 12, 6)): all(PrayerStatus.prayed),
    };
    final c = b(KarneBadges(d, now: sun).all(), 'comeback');
    expect(c.earned, isTrue);
    expect(c.key, 'comeback@2026-12-06');
    // Yeni kullanıcının ilk tam günü dönüş sayılmaz
    expect(b(KarneBadges({k(sun): all(PrayerStatus.prayed)}, now: sun).all(), 'comeback').earned, isFalse);
  });

  test('Yeniden Başlangıç: boş günler ve tek Kılmadı günü ara sayılmaz; araya boş gün girmesi bölmez', () {
    Map<String, Map<String, PrayerStatus>> around(Map<String, Map<String, PrayerStatus>> mid) => {
          k(DateTime(2026, 12, 1)): all(PrayerStatus.prayed),
          ...mid,
          k(DateTime(2026, 12, 8)): all(PrayerStatus.prayed),
        };
    // 2–7 Aralık boş: uygulama açılmadı, dönüş değil
    expect(b(KarneBadges(around({}), now: sun).all(), 'comeback').earned, isFalse);
    // Tek Kılmadı günü yetmez
    expect(b(KarneBadges(around({k(DateTime(2026, 12, 3)): all(PrayerStatus.missed)}), now: sun).all(), 'comeback').earned, isFalse);
    // Kılmadı, boş, Kılmadı: art arda sayılır
    expect(
        b(KarneBadges(around({k(DateTime(2026, 12, 3)): all(PrayerStatus.missed), k(DateTime(2026, 12, 5)): all(PrayerStatus.missed)}), now: sun).all(),
                'comeback')
            .earned,
        isTrue);
    // Araya Kıldı girerse ara sıfırlanır
    expect(
        b(KarneBadges(around({
                  k(DateTime(2026, 12, 3)): all(PrayerStatus.missed),
                  k(DateTime(2026, 12, 4)): {'fajr': PrayerStatus.prayed},
                  k(DateTime(2026, 12, 5)): all(PrayerStatus.missed),
                }), now: sun).all(),
                'comeback')
            .earned,
        isFalse);
  });

  test('Yalnız Muaf günler ara sayılmaz; Muaf + Kılmadı günü sayılır', () {
    final d = <String, Map<String, PrayerStatus>>{
      k(DateTime(2026, 12, 1)): all(PrayerStatus.prayed),
      for (var i = 2; i <= 6; i++) k(DateTime(2026, 12, i)): all(PrayerStatus.excused),
      k(DateTime(2026, 12, 7)): all(PrayerStatus.prayed),
    };
    expect(b(KarneBadges(d, now: sun).all(), 'comeback').earned, isFalse);
    final mixed = {
      ...d,
      k(DateTime(2026, 12, 3)): {'fajr': PrayerStatus.excused, 'dhuhr': PrayerStatus.missed},
      k(DateTime(2026, 12, 4)): {'fajr': PrayerStatus.missed},
    };
    expect(b(KarneBadges(mixed, now: sun).all(), 'comeback').earned, isTrue);
  });

  test('Kandil yalnız kandil günü ve ertesi gün görünür', () {
    DiniGunler.setEventsForTest([DiniGunEvent(gun('regaib'), DateTime(2026, 12, 10))]);
    bool has(DateTime d) => KarneBadges({}, now: d).all().any((x) => x.id == 'kandil');
    expect(has(DateTime(2026, 12, 9)), isFalse); // gün gelmeden
    expect(has(DateTime(2026, 12, 10)), isTrue);
    expect(has(DateTime(2026, 12, 11)), isTrue);
    expect(has(DateTime(2026, 12, 12)), isFalse);
    final n1 = b(KarneBadges({}, now: DateTime(2026, 12, 10)).all(), 'kandil').note;
    final n2 = b(KarneBadges({}, now: DateTime(2026, 12, 11)).all(), 'kandil').note;
    expect(n1, isNotEmpty);
    expect(n2, isNot(n1)); // bugün / dün ayrı yazılır
  });

  test('Kandil rozeti Muaf haftasında hesap dışı (kadın kayıtlı)', () {
    DiniGunler.setEventsForTest([DiniGunEvent(gun('regaib'), DateTime(2026, 12, 10))]);
    final data = {k(DateTime(2026, 12, 8)): {for (final p in prayerKeys) p: PrayerStatus.excused}};
    final f = b(KarneBadges(data, now: DateTime(2026, 12, 11), female: true).all(), 'kandil');
    expect(f.muaf, isTrue);
    expect(f.note, contains('🌙'));
    expect(b(KarneBadges(data, now: DateTime(2026, 12, 11)).all(), 'kandil').muaf, isFalse); // erkek kayıtlıda Muaf notu yok
  });

  test('Üç Aylar rozeti Muaf haftasını saymaz (kadın kayıtlı)', () {
    DiniGunler.setEventsForTest([DiniGunEvent(gun('uc_aylar'), DateTime(2026, 12, 7))]);
    final data = {
      k(DateTime(2026, 12, 7)): all(PrayerStatus.prayed),
      k(DateTime(2026, 12, 8)): all(PrayerStatus.excused),
    };
    int v(bool f) => b(KarneBadges(data, now: DateTime(2026, 12, 9), female: f).all(), 'uc_aylar_2026').value;
    expect(v(true), 0); // hafta tamamen hesap dışı: 0/0 → %0, eksik sayılmaz
    expect(v(false), lessThan(100));
    expect(b(KarneBadges(data, now: DateTime(2026, 12, 9), female: true).all(), 'uc_aylar_2026').note, contains('🌙'));
  });

  test('Ramazan rozeti Muaf haftasını tamamen saymaz (kadın kayıtlı)', () {
    // Ramazan pazartesi 2026-11-02, bayram 2026-12-02 (30 gün). İkinci hafta (9-15 Kasım) Muaf haftası.
    DiniGunler.setEventsForTest([
      DiniGunEvent(gun('ramazan'), DateTime(2026, 11, 2)),
      DiniGunEvent(gun('ramazan_bayrami'), DateTime(2026, 12, 2)),
    ]);
    final data = {
      for (var d = 2; d <= 8; d++) k(DateTime(2026, 11, d)): all(PrayerStatus.prayed),
      k(DateTime(2026, 11, 10)): all(PrayerStatus.excused),
      k(DateTime(2026, 11, 11)): all(PrayerStatus.prayed), // Muaf haftasında kılınan da sayılmaz
    };
    final f = b(KarneBadges(data, now: DateTime(2026, 11, 12), female: true).all(), 'ramazan_2026');
    expect(f.value, 7);
    expect(f.target, 30 - 7); // Muaf haftasının 7 günü hedeften düşer
    expect(f.note, contains('🌙'));
    final m = b(KarneBadges(data, now: DateTime(2026, 11, 12)).all(), 'ramazan_2026');
    expect(m.value, 8); // erkek kayıtlıda hafta düşmez
    expect(m.target, 29); // yalnız Muaf günü (10 Kasım) düşer
    expect(m.note, isEmpty);
  });

  test('Ramazan rozeti bayramla kaybolur', () {
    DiniGunler.setEventsForTest([
      DiniGunEvent(gun('ramazan'), DateTime(2026, 11, 1)),
      DiniGunEvent(gun('ramazan_bayrami'), DateTime(2026, 11, 30)),
    ]);
    bool has(DateTime now) => KarneBadges({}, now: now).all().any((x) => x.id.startsWith('ramazan_'));
    expect(has(DateTime(2026, 11, 29)), isTrue);
    expect(has(DateTime(2026, 11, 30)), isFalse);
  });

  test('Haftalık ve kandil rozeti her hafta/kandilde ayrı duyurulur, seviyeli rozet durak durak', () {
    final nextMon = mon.add(const Duration(days: 7));
    final k1 = b(KarneBadges({}, now: sun).all(), 'week_fajr').key;
    final k2 = b(KarneBadges({}, now: nextMon).all(), 'week_fajr').key;
    expect(k1, 'week_fajr@2026-12-07');
    expect(k2, isNot(k1));
    DiniGunler.setEventsForTest([DiniGunEvent(gun('kadir'), DateTime(2026, 12, 10))]);
    final l = KarneBadges({}, now: DateTime(2026, 12, 11)).all();
    expect(b(l, 'kandil').key, 'kandil@2026-12-10');
    expect(b(l, 'journey').key, 'journey:0');
  });
}
