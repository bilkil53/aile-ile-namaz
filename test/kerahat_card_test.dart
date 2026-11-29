import 'package:aile_ile_namaz/lang.dart';
import 'package:aile_ile_namaz/prayer_times.dart';
import 'package:aile_ile_namaz/settings.dart';
import 'package:aile_ile_namaz/widgets/kerahat_card.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Ekran testi: Kerahat Vakti zaman çizelgesi kartı açılır/kapanır, aralıklar ve "Şimdi" doğru.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  final day = DayTimes(
    date: DateTime(2026, 11, 25),
    imsak: '05:48',
    gunes: '07:15',
    ogle: '12:38',
    ikindi: '15:07',
    aksam: '17:08',
    yatsi: '18:32',
    fromDiyanet: true,
  );

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await AppSettings.init();
  });

  Future<void> show(WidgetTester t, {DateTime? now}) async {
    await t.pumpWidget(MaterialApp(
        home: Scaffold(
            body: SingleChildScrollView(
                child: KerahatCard(day: day, now: now)))));
    await t.pump();
  }

  testWidgets(
      'Kapalıyken başlık ve 3 vakit alt yazısı görünür, açıklamalar yok',
      (t) async {
    await Lang.set(AppLang.tr);
    await show(t);
    expect(find.text('Kerahat Vakti'), findsOneWidget);
    expect(find.text('Kılınmaması gereken 3 vakit'), findsOneWidget);
    expect(find.text('Serbest'), findsNothing);
  });

  testWidgets('Açılınca altı vakit ve üç kerahat aralığı saatleriyle görünür',
      (t) async {
    await Lang.set(AppLang.tr);
    await show(t);
    await t.tap(find.text('Kerahat Vakti'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    for (final v in ['İmsak Vakti', 'Güneş Doğuşu', 'Öğle Vakti', 'İkindi Vakti', 'Akşam Vakti', 'Yatsı Vakti']) {
      expect(find.text(v), findsOneWidget);
    }
    expect(find.text('Serbest'), findsNWidgets(3));
    expect(find.text('07:15 – 08:00\nHiçbir namaz kılınmaz'), findsOneWidget);
    expect(find.text('12:11 – 12:38\nHiçbir namaz kılınmaz'), findsOneWidget);
    expect(find.text('16:23 – 17:08\nHiçbir namaz kılınmaz'), findsOneWidget);
    expect(find.textContaining('Süreler yaklaşıktır'), findsOneWidget);
  });

  testWidgets('"Şimdi" yalnız o an içinde bulunulan aralıkta görünür', (t) async {
    await Lang.set(AppLang.tr);
    await show(t, now: DateTime(2026, 11, 25, 12, 20));
    await t.tap(find.text('Kerahat Vakti'));
    await t.pumpAndSettle();
    expect(find.text('Şimdi'), findsOneWidget);
    final chip = t.getTopLeft(find.text('Şimdi')).dy;
    final istiva = t.getTopLeft(find.textContaining('istiva')).dy;
    expect((chip - istiva).abs() < 20, isTrue);

    await show(t, now: DateTime(2026, 11, 25, 20, 0));
    await t.pumpAndSettle();
    expect(find.text('Şimdi'), findsNothing);
  });

  testWidgets('Açık kart imsaktan öğleye kadar sığar, gerisi kart içinde kaydırılır', (t) async {
    await Lang.set(AppLang.tr);
    await show(t);
    await t.tap(find.text('Kerahat Vakti'));
    await t.pumpAndSettle();
    final box = t.getRect(find.byType(Scrollbar));
    expect(t.getRect(find.text('İmsak Vakti')).top >= box.top, isTrue);
    expect(t.getRect(find.text('Öğle Vakti')).bottom <= box.bottom, isTrue);
    expect(t.getRect(find.text('Yatsı Vakti')).top > box.bottom, isTrue);

    await t.drag(find.byType(Scrollbar), const Offset(0, -1000));
    await t.pumpAndSettle();
    expect(t.getRect(find.text('Yatsı Vakti')).bottom <= box.bottom, isTrue);
  });

  testWidgets('İngilizcede başlık ve açıklamalar çevrilir', (t) async {
    await Lang.set(AppLang.en);
    await show(t);
    expect(find.text('Prohibited Prayer Times'), findsOneWidget);
    await t.tap(find.text('Prohibited Prayer Times'));
    await t.pumpAndSettle();
    expect(t.takeException(), isNull);
    expect(find.text('Unrestricted'), findsNWidgets(3));
    expect(find.text('Dhuhr'), findsOneWidget);
  });
}
