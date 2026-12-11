import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show PlatformException;
import 'package:supabase_flutter/supabase_flutter.dart' show PostgrestException;

import 'data.dart';
import 'lang.dart';
import 'log.dart';
import 'notifications.dart';
import 'settings.dart';

/// Uygulama kapalıyken de aile bildirimleri (Firebase Cloud Messaging).
///
/// Akış: telefon FCM'den bir cihaz adresi (token) alır → Supabase `devices` tablosuna yazılır
/// (RLS: herkes sadece kendi satırını görür). Aileden biri `pool_events`'e kayıt eklediğinde
/// veritabanı tetikleyicisi `push-family` sunucu fonksiyonunu çağırır; fonksiyon diğer üyelerin
/// cihazlarına bildirim gönderir. Uygulama açıkken bildirimi Realtime dinleyicisi gösterir.
class Push {
  // Firebase istemci ayarları (google-services.json karşılığı). Gizli değildir; APK'nın içinde de bulunur.
  // Güvenlik Firebase tarafında API kısıtlamalarıyla, veri güvenliği Supabase RLS ile sağlanır.
  static const _options = FirebaseOptions(
    apiKey: 'AIzaSyCgPOgKQPDXhtK2Y-xZkLW3oPHAD0_HPiQ',
    // Demo ayrı paket (com.bilkil53.aile_ile_namaz.demo) → Firebase'de ayrı uygulama kimliği
    appId: String.fromEnvironment('CHANNEL') == 'demo'
        ? '1:318839766364:android:9bc0e71ce66fcc212a5599'
        : '1:318839766364:android:485277e25d857b0f2a5599',
    messagingSenderId: '318839766364',
    projectId: 'aile-ile-namaz-app',
    storageBucket: 'aile-ile-namaz-app.firebasestorage.app',
  );

  /// Son hatanın ayrıntısı (Ayarlar'da dokununca gösterilir; destek için).
  static String lastErrorDetail = '';

  static String _detail(Object e) {
    if (e is PlatformException) {
      return 'code: ${e.code}\nmessage: ${e.message}\ndetails: ${e.details}\nstack: ${e.stacktrace ?? ''}';
    }
    return e.toString();
  }

  static bool _ready = false;

  /// Ayarlar'da gösterilen durum: telefonun anlık bildirime kayıtlı olup olmadığı.
  static final status = ValueNotifier<String>(t('Kontrol ediliyor…', 'Checking…'));
  static bool ok = false;
  static String? _token;
  static StreamSubscription<String>? _refreshSub;

  /// Çıkışta başlatılan, henüz bitmemiş cihaz adresi iptali (zaman aşımı onu durdurmaz).
  static Future<void>? _deleting;

  static Future<void>? _initF;

  /// Tek seferlik başlatma (aynı anda iki yerden çağrılsa da bir kez çalışır).
  static Future<void> init() => _initF ??= _init();

  static Future<void> _init() async {
    if (defaultTargetPlatform != TargetPlatform.android) return;
    Object? lastError;
    // Sessizce 3 kez dene (5 sn arayla); olmazsa Ayarlar'da uyarı göster
    for (var attempt = 1; attempt <= 3 && !_ready; attempt++) {
      try {
        if (Firebase.apps.isEmpty) {
          try {
            // google-services.json ile Android tarafında hazırlanan varsayılan uygulama
            await Firebase.initializeApp();
          } catch (e) {
            if (!(e is FirebaseException && e.code == 'duplicate-app')) {
              lastErrorDetail = _detail(e);
              // Yedek: aynı ayarlarla elle başlat
              await Firebase.initializeApp(options: _options);
            }
          }
        }
        Firebase.app(); // varsayılan uygulama gerçekten var mı?
        _ready = true;
      } on FirebaseException catch (e) {
        if (e.code == 'duplicate-app') {
          _ready = true; // zaten açık: sorun yok
        } else {
          lastError = e;
        }
      } catch (e) {
        lastError = e;
        lastErrorDetail = '${lastErrorDetail.isEmpty ? '' : '$lastErrorDetail\n\n--- yedek deneme ---\n'}${_detail(e)}';
      }
      if (!_ready && attempt < 3) await Future<void>.delayed(const Duration(seconds: 5));
    }
    if (!_ready) {
      _initF = null; // sonraki açılışta / "tekrar dene"de yeniden denensin
      _set(false, t('Firebase başlatılamadı', 'Firebase could not start') + ' (${_short(lastError ?? t('bilinmeyen hata', 'unknown error'))})');
      return;
    }
    _listenForeground();
  }

  static StreamSubscription<RemoteMessage>? _fg;

  /// Uygulama açıkken Android bildirimi kendisi göstermez. Aile olayları canlı bağlantıyla zaten
  /// gösterildiği için (çift olmasın) burada yalnız Pro yenileme hatırlatması gösterilir.
  static void _listenForeground() {
    _fg ??= FirebaseMessaging.onMessage.listen((m) {
      final n = m.notification;
      if (m.data['type'] == 'PRO_RENEWAL' && n != null) {
        Notifications.showFamily(99001, n.title ?? '', n.body ?? '');
      }
    });
  }

  /// Giriş yapılmışsa ve aile bildirimleri açıksa cihazı kaydeder.
  static Future<void> register() async {
    if (!ok) status.value = t('Hazırlanıyor…', 'Preparing…');
    await init();
    if (!_ready) return;
    if (isGuest) return _set(false, t('Giriş yapılmadı', 'Not signed in'));
    // Ücretsizde de kayıtlı kalır: katılım ve Pro isteği bildirimleri herkese gider (sunucu namaz/kaza/dua
    // bildirimlerini Pro kilidi açıksa ücretsiz kişiye göndermez; filtre sunucuda push_allowed_recipients).
    // Aile bildirimleri kapalıysa da cihaz kayıtlı kalır (family_alerts=false): zorunlu "seni bekliyor" bildirimi
    // (geçiş 75) gitsin; sunucu diğer aile bildirimlerini bu cihaza göndermez. Sunucuda 75 yoksa eski davranış: kayıt silinir.
    if (!AppSettings.familyAlerts && _noFamilyCol) {
      await unregister();
      return _set(false, t('Aile bildirimleri kapalı', 'Family notifications are off'));
    }
    try {
      final fm = FirebaseMessaging.instance;
      // Önceki hesabın çıkışında başlayan adres iptali geç biterse yeni hesabın adresini de iptal
      // ederdi: yeni adres istenmeden önce o iptalin bitmesi beklenir (en fazla 10 sn)
      final del = _deleting;
      if (del != null) {
        try {
          await del.timeout(const Duration(seconds: 10));
        } catch (_) {}
      }
      await fm.setAutoInitEnabled(true);
      String? tok;
      for (var i = 0; i < 3 && tok == null; i++) {
        try {
          // İnternet yokken getToken hiç dönmeyebilir: Ayarlar "Kontrol ediliyor…"da takılı kalmasın
          tok = await fm.getToken().timeout(const Duration(seconds: 15));
        } catch (e) {
          if (i == 2 || e is TimeoutException) rethrow; // internet yok: 3 kez beklemeden bildir
          await Future<void>.delayed(const Duration(seconds: 5));
        }
      }
      if (tok == null) return _set(false, t('Cihaz adresi alınamadı', 'Could not get the device address'));
      await _save(tok, strict: true);
      _refreshSub ??= fm.onTokenRefresh.listen(_save);
      if (!AppSettings.familyAlerts) {
        if (_noFamilyCol) {
          await unregister();
        }
        return _set(false, t('Aile bildirimleri kapalı', 'Family notifications are off'));
      }
      _set(true, t('Hazır ✓ Uygulama kapalıyken de bildirim gelir', 'Ready ✓ Notifications arrive even when the app is closed'));
    } catch (e) {
      lastErrorDetail = _detail(e);
      _set(
          false,
          e is TimeoutException
              ? t('İnternet yok: kayıt yapılamadı', 'No internet: could not register')
              : t('Kayıt olmadı: ', 'Registration failed: ') + _short(e));
    }
  }

  static bool _noFamilyCol = false; // sunucuda geçiş 75 yok: family_alerts yazılmaz
  static Future<void> _save(String t, {bool strict = false}) async {
    if (isGuest) return;
    _token = t;
    Future<void> up(bool withFamily) => supa.from('devices').upsert({
          'user_id': myId,
          'fcm_token': t,
          'platform': 'android',
          'notify_prayer': AppSettings.notifyPrayer,
          'notify_kaza': AppSettings.notifyKaza,
          'notify_dua': AppSettings.notifyDua,
          'lock_screen': AppSettings.lockScreen,
          if (withFamily) 'family_alerts': AppSettings.familyAlerts,
          'lang': Lang.code, // aile bildirimleri bu cihaza bu dilde gelir (sunucu seçer)
          'updated_at': DateTime.now().toUtc().toIso8601String(),
        }, onConflict: 'user_id,fcm_token').timeout(const Duration(seconds: 10));
    try {
      try {
        await up(!_noFamilyCol);
      } on PostgrestException catch (e) {
        if (_noFamilyCol || (e.code != 'PGRST204' && e.code != '42703')) rethrow;
        _noFamilyCol = true; // sütun yok: eski sunucu
        await up(false);
      }
    } catch (e) {
      if (strict) rethrow;
    }
  }

  static void _set(bool good, String text) {
    ok = good;
    status.value = text;
  }

  static String _short(Object e) {
    final s = e.toString();
    return s.length > 90 ? '${s.substring(0, 90)}…' : s;
  }

  /// Çıkış yaparken / aile bildirimleri kapatılınca bu cihaza bildirim gitmesin.
  /// [signOut]: çıkışta cihaz adresi (token) de iptal edilir; sunucudaki satır silinemediyse bile
  /// (internet yok) eski adrese giden bildirim telefona ulaşmaz, sunucu geçersiz adresi kendisi siler.
  /// Hiçbir hata çıkışı engellemez.
  static Future<void> unregister({bool signOut = false}) async {
    await init();
    if (!_ready || isGuest) return;
    const wait = Duration(seconds: 6);
    try {
      final t = _token ?? await FirebaseMessaging.instance.getToken().timeout(wait);
      if (t != null) await supa.from('devices').delete().eq('user_id', myId).eq('fcm_token', t).timeout(wait);
    } catch (e) {
      Log.warn('bildirim', e);
    }
    if (!signOut) return;
    try {
      // Yenilenen adres çıkış bitmeden bu hesaba yeniden kaydedilmesin (register tekrar dinler)
      await _refreshSub?.cancel();
      _refreshSub = null;
      final del = _deleting = FirebaseMessaging.instance.deleteToken();
      unawaited(del.whenComplete(() {
        if (identical(_deleting, del)) _deleting = null;
      }).catchError((_) {}));
      _token = null;
      await del.timeout(wait);
    } catch (e) {
      Log.warn('bildirim', e);
    }
  }
}
