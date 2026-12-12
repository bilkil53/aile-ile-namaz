// Giriş yapılmış kullanıcı akışı: CI'da yalnızca TEST_EMAIL / TEST_PASSWORD gizli ayarları varsa çalışır.
// Test hesabı Supabase'de e-posta + şifreyle açılmış ayrı bir kullanıcıdır (Google hesabı şifresi değildir).
// Giriş, uygulamanın Google ekranı yerine doğrudan Supabase'e yapılır (Google otomatik girişi engeller).
//   flutter test integration_test/signed_in_test.dart --dart-define=UI_TEST=true \
//     --dart-define=TEST_EMAIL=... --dart-define=TEST_PASSWORD=... --dart-define=TEST_LANG=tr
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:aile_ile_namaz/main.dart' as app;
import 'package:aile_ile_namaz/member_icon.dart';

const lang = String.fromEnvironment('TEST_LANG', defaultValue: 'tr');
const en = lang == 'en';
String L(String tr, String english) => en ? english : tr;
const email = String.fromEnvironment('TEST_EMAIL');
const password = String.fromEnvironment('TEST_PASSWORD');

Future<void> pumpUntil(WidgetTester t, Finder f, {Duration timeout = const Duration(seconds: 45)}) async {
  final end = DateTime.now().add(timeout);
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 250));
    if (f.evaluate().isNotEmpty) return;
  }
  throw TestFailure('Ekranda bulunamadı ($timeout): $f');
}

Future<void> settle(WidgetTester t, [int frames = 8]) async {
  for (var i = 0; i < frames; i++) {
    await t.pump(const Duration(milliseconds: 150));
  }
}

void noErrorDialog(String where) {
  expect(find.text(L('Bir hata oluştu', 'An error occurred')), findsNothing, reason: '$where: uygulamada hata penceresi açıldı');
}

/// Açılışta çıkabilecek pencereleri (KVKK onayı, bildirim ayarı) kapatır; ana ekran görünene kadar.
Future<void> passStartupDialogs(WidgetTester t, Finder home) async {
  final kvkk = find.text(L('Kişisel verilerin korunması (KVKK)', 'Protection of personal data (KVKK)'));
  final end = DateTime.now().add(const Duration(seconds: 90));
  DateTime? quiet; // ana ekran açık ve pencere yokken geçen süre (pencereler sırayla, gecikmeli açılabilir)
  while (DateTime.now().isBefore(end)) {
    await t.pump(const Duration(milliseconds: 250));
    if (find.byType(AlertDialog).evaluate().isNotEmpty) quiet = null;
    if (kvkk.evaluate().isNotEmpty) {
      // İki kutuyu da işaretle, "Devam et"
      final boxes = find.descendant(of: find.byType(AlertDialog), matching: find.byType(Checkbox));
      for (final b in boxes.evaluate().toList()) {
        await t.tap(find.byWidget(b.widget));
        await settle(t, 2);
      }
      await t.tap(find.text(L('Devam et', 'Continue')));
      await settle(t, 6);
      continue;
    }
    // Cinsiyet kilidi ikinci onayı ("Evet, Erkek (3)"): düğme 3 sn sonra açılır (12 Ara 2026); beklenip basılır
    final lock = find.descendant(of: find.byType(AlertDialog), matching: find.textContaining(L('Evet, ', 'Yes, ')));
    if (lock.evaluate().isNotEmpty) {
      // Gerçek cihazda geri sayım gerçek zamanlı: 3 sn'den uzun beklenir, sayaç (parantez) kalkana kadar
      for (var i = 0; i < 20 && find.descendant(of: find.byType(AlertDialog), matching: find.textContaining('(')).evaluate().isNotEmpty; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 500));
        await settle(t, 2);
      }
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.textContaining(L('Evet, ', 'Yes, '))).last);
      await settle(t, 6);
      continue;
    }
    // Bireyselde zorunlu cinsiyet teyidi (cinsiyet + uygun simge; kapatılamaz): Erkek ve ilk simge seçilir
    final gender = find.text(L('1. Cinsiyetin', '1. Your gender'));
    if (gender.evaluate().isNotEmpty) {
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(L('Erkek', 'Male'))).first);
      await settle(t, 4);
      // Simge: pencere içindeki ilk simge (çipler de GestureDetector içerir; simgeye doğrudan basılır)
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.byType(MemberIcon)).first);
      await settle(t, 4);
      await t.tap(find.descendant(of: find.byType(AlertDialog), matching: find.text(L('Kaydet', 'Save'))).last);
      await settle(t, 6);
      continue;
    }
    if (find.byType(AlertDialog).evaluate().isNotEmpty) {
      // Bildirim sağlığı vb. bilgi pencereleri: "Sonra" / "Kapat" / "Later" / "Close"
      for (final s in ['Sonra', 'Kapat', 'Tamam', 'Later', 'Close', 'OK']) {
        final b = find.descendant(of: find.byType(AlertDialog), matching: find.text(s));
        if (b.evaluate().isNotEmpty) {
          await t.tap(b.first);
          await settle(t, 4);
          break;
        }
      }
      continue;
    }
    if (home.evaluate().isNotEmpty) {
      quiet ??= DateTime.now();
      if (DateTime.now().difference(quiet) > const Duration(seconds: 5)) return;
    }
  }
  throw TestFailure('Giriş sonrası ana ekran açılmadı');
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Giriş yapılmış kullanıcı ($lang): KVKK → Bugün işaretleme → 4 sekme → Ayarlar', (t) async {
    if (email.isEmpty || password.isEmpty) {
      markTestSkipped('TEST_EMAIL / TEST_PASSWORD verilmedi');
      return;
    }
    // Daha önce sorulmuş sayılan tek seferlik sorular (testi bekletmesin)
    SharedPreferences.setMockInitialValues({'lang': lang, 'askedLockScreen': true, 'notifyHealthAsked': true, 'askedGender': true});
    await app.main();
    await settle(t, 4);

    final auth = Supabase.instance.client.auth;
    try {
      final res = await auth.signInWithPassword(email: email, password: password);
      expect(res.session, isNotNull, reason: 'Test hesabıyla giriş yapılamadı');
    } on AuthException catch (e) {
      // Sunucuda e-posta ile giriş kapalıysa test atlanır (ayar açılınca kendiliğinden çalışır)
      if (e.code == 'email_provider_disabled') {
        markTestSkipped('Supabase: e-posta ile giriş kapalı (Authentication → Sign In / Providers → Email)');
        return;
      }
      rethrow;
    }

    final bar = find.byType(BottomNavigationBar);
    await passStartupDialogs(t, bar);
    noErrorDialog('Giriş sonrası');

    // 1) Bugün: vakit kartına dokun → giriş penceresi ÇIKMAMALI (giriş yapılmış kullanıcı)
    final todayList = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down);
    await pumpUntil(t, todayList);
    final sabah = find.ancestor(of: find.text(L('Sabah', 'Fajr')), matching: find.byType(InkWell));
    await t.scrollUntilVisible(sabah, 200, scrollable: todayList.first, maxScrolls: 30);
    await t.ensureVisible(sabah.first);
    await settle(t, 4);
    await t.tap(sabah.first);
    await settle(t, 8);
    expect(find.text(L('Google Girişi Gerekir', 'Google Sign-in Required')), findsNothing,
        reason: 'Giriş yapılmış kullanıcıya giriş penceresi çıktı');
    noErrorDialog('Bugün işaretleme');

    // 2) Dört sekme açılıyor ve çökmüyor (giriş yapılmış hâlde sunucudan veri çekerek)
    for (final tab in en ? ['Family', 'Kaza', 'Report', 'Today'] : ['Aile Havuzu', 'Kaza', 'Karne', 'Bugün']) {
      final f = find.descendant(of: bar, matching: find.text(tab));
      await pumpUntil(t, f);
      await t.tap(f);
      await settle(t, 14);
      // Test hesabı ücretsiz sürümdeyse kilitli sekme Pro penceresi açar: pencere kapatılır, devam edilir
      final proDlg = find.text(L('Pro özellik', 'Pro feature'));
      if (proDlg.evaluate().isNotEmpty) {
        await t.tap(find.text(L('Kapat', 'Close')).last);
        await settle(t, 4);
        expect(proDlg, findsNothing, reason: '$tab: Pro penceresi kapanmadı');
      }
      noErrorDialog('$tab sekmesi');
      expect(t.takeException(), isNull, reason: '$tab sekmesinde hata');
    }

    // 3) Ayarlar: giriş yapılmış kullanıcıya özel bölümler görünüyor
    await t.tap(find.byIcon(Icons.settings).first);
    await pumpUntil(t, find.text(L('Ayarlar', 'Settings')));
    final list = find.byWidgetPredicate((w) => w is Scrollable && w.axisDirection == AxisDirection.down).last;
    final export = find.text(L('Verilerimi indir', 'Download my data'));
    await t.scrollUntilVisible(export, 300, scrollable: list, maxScrolls: 40);
    expect(export, findsOneWidget);
    noErrorDialog('Ayarlar');

    await auth.signOut();
    await settle(t, 6);
  }, timeout: const Timeout(Duration(minutes: 8)));
}
