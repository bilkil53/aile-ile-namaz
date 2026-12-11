import 'package:aile_ile_namaz/local_store.dart';
import 'package:aile_ile_namaz/pro.dart';
import 'package:aile_ile_namaz/settings.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Aynı telefonda hesap değişince bir hesabın verisi diğerine geçmemeli.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> start(Map<String, Object> values) async {
    SharedPreferences.setMockInitialValues(values);
    await AppSettings.init();
  }

  const userData = <String, Object>{
    'queue': '[{"t":"prayer","date":"2026-11-08","key":"fajr","status":"PRAYED"}]',
    'lp_2026-11-08': '{"fajr":"PRAYED"}',
    'lk': '{"FAJR":[3,1]}',
    'myName': 'Ali',
    'familySnapshot': '{}',
    'childWeek': '{}',
    'cuma.myGender': 'm',
    'cuma.asked': true,
  };
  const deviceData = <String, Object>{'cityName': 'Ankara', 'pt_2026-11-08': '{}', 'familyAlerts': true};

  test('Hangi anahtarların hesaba ait olduğu', () {
    for (final k in userData.keys) {
      expect(LocalStore.isUserKey(k), isTrue, reason: k);
    }
    for (final k in deviceData.keys) {
      expect(LocalStore.isUserKey(k), isFalse, reason: k);
    }
  });

  test('Başka hesap girince önceki hesabın kuyruğu ve verisi silinir, cihaz ayarları kalır', () async {
    await start({...userData, ...deviceData, 'store.owner': 'A'});
    expect(LocalStore.bindUser('B'), isTrue);
    expect(LocalStore.queue(), isEmpty);
    expect(LocalStore.pendingCount, 0);
    for (final k in userData.keys) {
      expect(AppSettings.prefs.containsKey(k), isFalse, reason: k);
    }
    for (final k in deviceData.keys) {
      expect(AppSettings.prefs.containsKey(k), isTrue, reason: k);
    }
    expect(AppSettings.prefs.getString('store.owner'), 'B');
  });

  test('Aynı hesap tekrar girince hiçbir şey silinmez', () async {
    await start({...userData, 'store.owner': 'A'});
    expect(LocalStore.bindUser('A'), isFalse);
    expect(LocalStore.pendingCount, 1);
    expect(AppSettings.prefs.getString('lk'), isNotNull);
  });

  test('Eski sürümden gelen sahipsiz veri ilk hesabındır (güncellemede bekleyen kayıt kaybolmaz)', () async {
    await start({...userData});
    expect(LocalStore.bindUser('A'), isFalse);
    expect(LocalStore.pendingCount, 1);
    expect(AppSettings.prefs.getString('store.owner'), 'A');
  });

  test('Çıkışta hesabın telefondaki verisi silinir', () async {
    await start({...userData, ...deviceData, 'store.owner': 'A'});
    LocalStore.wipeUserData();
    expect(LocalStore.pendingCount, 0);
    expect(AppSettings.prefs.containsKey('store.owner'), isFalse);
    expect(AppSettings.prefs.getString('cityName'), 'Ankara');
  });

  test('Vaktin bekliyor / bulutta işareti kuyruğa göre değişir ve ekrana haber verilir', () async {
    await start({'store.owner': 'A'});
    var changes = 0;
    void listener() => changes++;
    LocalStore.queueChanged.addListener(listener);
    addTearDown(() => LocalStore.queueChanged.removeListener(listener));
    expect(LocalStore.isPrayerPending('2026-11-09', 'fajr'), isFalse);
    final op = <String, dynamic>{'t': 'prayer', 'date': '2026-11-09', 'key': 'fajr', 'status': 'PRAYED'};
    await LocalStore.enqueue(op);
    expect(LocalStore.isPrayerPending('2026-11-09', 'fajr'), isTrue);
    expect(LocalStore.isPrayerPending('2026-11-09', 'isha'), isFalse);
    await LocalStore.removeOp(op);
    expect(LocalStore.isPrayerPending('2026-11-09', 'fajr'), isFalse);
    expect(changes, greaterThanOrEqualTo(2));
  });

  group('Gönderilmemiş kayıtlar kaybolmaz (hesap adına saklanır)', () {
    test('Hesap değişince A kayıtları saklanır, B göremez; A dönünce geri gelir', () async {
      await start({...userData, 'store.owner': 'A'});
      expect(LocalStore.bindUser('B'), isTrue);
      expect(LocalStore.pendingCount, 0); // B, A'nın kaydını göremez / gönderemez
      expect(LocalStore.parkedCount('A'), 1);
      expect(LocalStore.parkedCount('B'), 0);
      LocalStore.wipeUserData(); // B çıkış yaptı
      expect(LocalStore.parkedCount('A'), 1); // çıkış temizliği saklananı silmez
      LocalStore.bindUser('A');
      expect(LocalStore.pendingCount, 1); // A geri geldi: kayıt gönderilmek üzere kuyrukta
      expect(LocalStore.queue().single['key'], 'fajr');
      expect(LocalStore.parkedCount('A'), 0);
    });

    test('Saklanan kaza sayısı 3 günden sonra atılır (yeni değeri ezmesin), namaz işareti kalır', () async {
      await start({...userData, 'store.owner': 'A'});
      await AppSettings.prefs.setString('queue',
          '[{"t":"prayer","date":"2026-11-08","key":"fajr","status":"PRAYED"},{"t":"kaza","type":"FAJR","o":3,"c":1}]');
      await LocalStore.parkPending('A', now: DateTime.now().subtract(const Duration(days: 4)));
      LocalStore.wipeUserData();
      expect(LocalStore.restoreParked('A'), 1);
      expect(LocalStore.queue().single['t'], 'prayer');
      expect(LocalStore.queue().single.containsKey('pa'), isFalse);
    });

    test('Muaf haftası durumu çıkışta saklanır, aynı hesap girince geri gelir; başka hesaba geçmez', () async {
      await start({
        ...userData,
        'store.owner': 'A',
        'muaf.start': '2026-12-08',
        'muaf.broken': '2026-12-09',
        'muaf.dirty': true,
        'muaf.auto': ['2026-12-08|asr'],
      });
      LocalStore.parkMuaf('A');
      LocalStore.wipeUserData();
      expect(AppSettings.prefs.getString('muaf.start'), isNull);
      // Başka hesap: A'nın durumu yüklenmez
      expect(LocalStore.restoreMuaf('B'), isFalse);
      expect(AppSettings.prefs.getString('muaf.start'), isNull);
      // Aynı hesap: hepsi geri gelir (gönderilmemiş işareti dahil)
      expect(LocalStore.restoreMuaf('A'), isTrue);
      expect(AppSettings.prefs.getString('muaf.start'), '2026-12-08');
      expect(AppSettings.prefs.getString('muaf.broken'), '2026-12-09');
      expect(AppSettings.prefs.getBool('muaf.dirty'), isTrue);
      expect(AppSettings.prefs.getStringList('muaf.auto'), ['2026-12-08|asr']);
      // Bir kez yüklenir; hesap silmede saklanan durum da silinir
      expect(LocalStore.restoreMuaf('A'), isFalse);
      LocalStore.parkMuaf('A');
      LocalStore.dropParked('A');
      LocalStore.wipeUserData();
      expect(LocalStore.restoreMuaf('A'), isFalse);
    });

    test('30 günden eski saklanan kayıtlar atılır', () async {
      await start({...userData, 'store.owner': 'A'});
      await LocalStore.parkPending('A', now: DateTime.now().subtract(const Duration(days: 31)));
      LocalStore.wipeUserData();
      expect(LocalStore.restoreParked('A'), 0);
      expect(LocalStore.pendingCount, 0);
    });

    test('Telefondaki daha yeni kayıt saklanan eskisini ezmez', () async {
      await start({...userData, 'store.owner': 'A'});
      await LocalStore.parkPending('A');
      await AppSettings.prefs.setString('queue', '[{"t":"prayer","date":"2026-11-08","key":"fajr","status":"MISSED"}]');
      LocalStore.restoreParked('A');
      expect(LocalStore.queue().single['status'], 'MISSED');
    });

    test('Hesap silinince saklanan kayıtlar da silinir', () async {
      await start({...userData, 'store.owner': 'A'});
      await LocalStore.parkPending('A');
      LocalStore.dropParked('A');
      expect(LocalStore.parkedCount('A'), 0);
    });

    test('Saklama diske yazılınca true döner ve kayıt kalıcıdır', () async {
      await start({...userData, 'store.owner': 'A'});
      expect(await LocalStore.parkPending('A'), isTrue);
      expect(AppSettings.prefs.getString('parked.v1'), contains('"A"'));
      LocalStore.wipeUserData();
      expect(LocalStore.parkedCount('A'), 1);
    });

    test('Saklanamazsa kuyruk ve sahibi silinmez, diğer kişisel veriler silinir (fail-closed)', () async {
      await start({...userData, ...deviceData, 'store.owner': 'A'});
      LocalStore.wipeUserData(keepQueue: true);
      expect(LocalStore.pendingCount, 1);
      expect(AppSettings.prefs.getString('store.owner'), 'A');
      expect(AppSettings.prefs.getString('myName'), isNull);
      expect(AppSettings.prefs.getString('lk'), isNull);
      expect(AppSettings.prefs.getString('cityName'), 'Ankara');
      // Aynı hesap tekrar girince kuyruk yerinde, başka hesap girince önce saklanır
      expect(LocalStore.bindUser('A'), isFalse);
      expect(LocalStore.pendingCount, 1);
      expect(LocalStore.bindUser('B'), isTrue);
      expect(LocalStore.pendingCount, 0);
      expect(LocalStore.parkedCount('A'), 1);
    });

    test('Giriş yokken (local) ya da boş kuyrukta saklama yapılmaz', () async {
      await start({'store.owner': 'A'});
      expect(await LocalStore.parkPending('A'), isTrue); // saklanacak kayıt yok: başarı sayılır
      await LocalStore.parkPending('local');
      expect(LocalStore.parkedCount('A'), 0);
      expect(LocalStore.parkedCount('local'), 0);
    });
  });

  test('Çıkışta bellekteki Pro durumu sıfırlanır: sonraki hesap öncekinin Pro\'sunu devralmaz', () async {
    final until = DateTime.now().add(const Duration(days: 30)).millisecondsSinceEpoch;
    await start({'pro.until': until, 'pro.source': 'paid', 'pro.trialUntil': until, 'pro.trialStart': until});
    Pro.loadCached();
    Pro.isTester = true;
    Pro.requests.value = {'A-uye': DateTime.now()};
    Pro.requestNames = {'A-uye': 'Kızın'};
    expect(Pro.until, isNotNull);

    Pro.reset();
    await Future<void>.delayed(Duration.zero);
    expect(Pro.until, isNull);
    expect(Pro.source, isNull);
    expect(Pro.trialUntil, isNull);
    expect(Pro.trialStart, isNull);
    expect(Pro.isTester, isFalse);
    expect(Pro.requests.value, isEmpty);
    expect(Pro.requestNames, isEmpty);
  });
}
