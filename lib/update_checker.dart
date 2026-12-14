import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'data.dart';
import 'kvkk.dart';
import 'lang.dart';
import 'local_store.dart';
import 'log.dart';
import 'settings.dart';
import 'theme.dart';

/// "Taşındı" penceresinin kaldırma kilidi: düğme açık mı, kaç kayıt gönderilmedi, kaç kayıt uyarıyla kaybolabilir.
typedef MoveLock = ({bool canUninstall, int unsent, int atRisk});

/// Güncelleme iki kanaldan yapılır (derlemede `--dart-define=STORE=` ile seçilir):
/// - `github` (varsayılan): GitHub Releases'taki son APK uygulama içinde indirilir, Android kurulum ekranı açılır.
/// - `play`: Google Play'in uygulama içi güncelleme sistemi kullanılır (Play kuralları APK indirmeyi yasaklar).
/// Karşılaştırma derleme numarasıyla yapılır (yayın etiketi main v1.N / demo v11.N = versionCode N + 1).
class UpdateChecker {
  static const store = String.fromEnvironment('STORE', defaultValue: 'github');
  static bool get isPlay => store == 'play';

  /// Kanal (`--dart-define=CHANNEL=`): `stable` (varsayılan, ailenin uygulaması) ya da `demo`
  /// (Pro/Demo test uygulaması). Demo sürümleri GitHub'da "ön sürüm" olarak yayınlanır;
  /// stabil uygulama yalnızca normal son sürüme baktığı için demo'yu hiç görmez.
  static const channel = String.fromEnvironment('CHANNEL', defaultValue: 'stable');
  static bool get isDemo => channel == 'demo';

  static const _repo = 'https://github.com/bilkil53/aile-ile-namaz';
  static const _api = 'https://api.github.com/repos/bilkil53/aile-ile-namaz/releases';

  /// Demo'da indirilecek yayının etiketi (rN); son sürüm sorgusunda bulunur.
  static String _demoTag = '';

  /// Kararlı kanalda son sürüm denetiminde görülen etiket: indirme ve dosya özeti aynı yayına bağlanır.
  static String _tag = '';

  /// İndirme klasörü: etiket biliniyorsa o yayına sabit adres, bilinmiyorsa "en son" adresi.
  static String assetBase(String tag) =>
      buildOfTag(tag) > 0 ? '$_repo/releases/download/$tag' : '$_repo/releases/latest/download';

  static String get _base => isDemo ? '$_repo/releases/download/$_demoTag' : assetBase(_tag);
  static String get _prefix => isDemo ? 'aile-ile-namaz-demo' : 'aile-ile-namaz';
  static String get downloadUrl => '$_base/$_prefix.apk';

  static bool _checked = false;

  /// Desteklenen en düşük derleme numarası (docs/app.json → GitHub Pages). Bundan eski sürümde
  /// güncelleme penceresi "Sonra" seçeneği olmadan gösterilir. Okunamazsa 0 (zorlama yok):
  /// internet yokken uygulama kilitlenmez.
  static const _configUrl = 'https://bilkil53.github.io/aile-ile-namaz/app.json';

  @visibleForTesting
  static int parseMinBuild(String body) {
    try {
      final v = (jsonDecode(body) as Map<String, dynamic>)['min_build'];
      return v is int && v > 0 ? v : 0;
    } catch (_) {
      return 0;
    }
  }

  /// Uygulama başka yere taşındıysa (ör. Google Play) bu kanalın yeni adresi: docs/app.json
  /// `"move_to": {"stable": "...", "demo": "..."}`. Varsa kapatılamayan "taşındı" penceresi açılır.
  /// Yalnız https ve bilinen alan adları kabul edilir; bozuk/eksik veride null (yönlendirme yok).
  @visibleForTesting
  static String? parseMoveUrl(String body, String channel) {
    try {
      final m = (jsonDecode(body) as Map<String, dynamic>)['move_to'];
      final v = m is Map ? m[channel] : null;
      final u = v is String ? Uri.tryParse(v.trim()) : null;
      if (u == null || u.scheme != 'https' || !_moveHosts.contains(u.host)) return null;
      return u.toString();
    } catch (_) {
      return null;
    }
  }

  static const _moveHosts = {'play.google.com', 'bilkil53.github.io'};

  /// Yönlendirmenin üst sınırı: `"move_below": {"stable": N}` varsa yalnız N'den eski derlemeler
  /// yönlendirilir (yeni adresten kurulan sürüm yeniden yönlendirilmez). Yoksa sınır yok;
  /// varsa ama bozuksa 0 (kimse yönlendirilmez).
  @visibleForTesting
  static int parseMoveBelow(String body, String channel) {
    try {
      final m = (jsonDecode(body) as Map<String, dynamic>)['move_below'];
      if (m == null) return 1 << 31;
      final v = m is Map ? m[channel] : null;
      if (v == null && m is Map) return 1 << 31;
      return v is int && v > 0 ? v : 0;
    } catch (_) {
      return 0;
    }
  }

  /// docs/app.json gövdesi; okunamazsa null (zorlama ve yönlendirme yok).
  static Future<String?> _fetchConfig() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 6);
    try {
      final req = await client.getUrl(Uri.parse(_configUrl));
      final res = await req.close().timeout(const Duration(seconds: 8));
      if (res.statusCode != 200) return null;
      return await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 8));
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// Kanalın son yayını (GitHub API gövdesi). Stabil: /releases/latest. Demo: en yeni "demo" ön sürümü.
  static Future<Map<String, dynamic>?> _fetchLatest() async {
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(isDemo ? '$_api?per_page=30' : '$_api/latest'));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'aile-ile-namaz-app');
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null;
      final data = jsonDecode(await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 15)));
      Map<String, dynamic>? body;
      if (isDemo) {
        for (final r in (data as List).cast<Map<String, dynamic>>()) {
          final name = (r['name'] as String? ?? '').toLowerCase();
          if (r['prerelease'] == true && name.contains('demo')) {
            body = r;
            break;
          }
        }
        if (body != null) _demoTag = body['tag_name'] as String? ?? '';
      } else {
        body = data as Map<String, dynamic>;
      }
      return body;
    } catch (_) {
      return null;
    } finally {
      client.close();
    }
  }

  /// GitHub'daki son sürüm: (numara, açıklamanın ilk satırı). Hata olursa null.
  static Future<(int, String)?> latest() async {
    if (isPlay) {
      final cur = await currentBuild();
      return await _playAvailable() ? (cur + 1, t('Google Play\'de yeni güncelleme var.', 'A new update is available on Google Play.')) : (cur, '');
    }
    final body = await _fetchLatest();
    if (body == null) return null;
    final tag = body['tag_name'] as String? ?? '';
    final n = buildOfTag(tag);
    if (n > 0 && !isDemo) _tag = tag;
    return (n, notesOf(body['body'] as String?).join('\n'));
  }

  /// Yayın açıklamasındaki "What's new" maddeleri. Derleme bunları YENILIKLER.md'den yazar:
  /// `- 🔔 Türkçe metin | English text` (İngilizcede baştaki simge Türkçe kısımdan alınır).
  /// Bölüm yoksa (eski yayınlar) açıklamanın ilk satırı tek madde olur.
  static List<String> notesOf(String? body, {bool? en}) {
    final lines = (body ?? '').split('\n');
    final items = <String>[];
    var inList = false;
    for (final raw in lines) {
      final l = raw.trim();
      if (l.startsWith('#') || l == '---') {
        if (inList) break;
        inList = l.startsWith('## ') && l.contains("What's new");
        continue;
      }
      if (!inList || !l.startsWith('- ')) continue;
      final parts = l.substring(2).split(' | ');
      final (lead, tr) = splitLead(parts[0].trim());
      final useEn = (en ?? Lang.isEn) && parts.length > 1 && parts[1].trim().isNotEmpty;
      final text = useEn ? parts[1].trim() : tr;
      if (text.isNotEmpty) items.add(lead.isEmpty ? text : '$lead $text');
    }
    if (items.isEmpty && lines.first.trim().isNotEmpty) items.add(lines.first.trim());
    return items;
  }

  /// Maddenin başındaki simge (emoji) ve metin. Harf/rakamla başlıyorsa simge yok.
  static (String, String) splitLead(String s) {
    final c = s.characters;
    if (c.isEmpty || RegExp(r'''^[\p{L}\p{N}"'“(*]''', unicode: true).hasMatch(c.first)) return ('', s);
    return (c.first, c.skip(1).toString().trim());
  }

  /// İndirme adresinden GitHub API'deki dosyanın SHA-256 değeri ("digest": "sha256:…"). Yoksa null.
  static Future<String?> _expectedSha256(String url) async {
    final m = RegExp(r'github\.com/([^/]+/[^/]+)/releases/(?:latest/download|download/([^/]+))/([^/?#]+)').firstMatch(url);
    if (m == null) return null;
    final api = m.group(2) == null
        ? 'https://api.github.com/repos/${m.group(1)}/releases/latest'
        : 'https://api.github.com/repos/${m.group(1)}/releases/tags/${m.group(2)}';
    final client = HttpClient()..connectionTimeout = const Duration(seconds: 8);
    try {
      final req = await client.getUrl(Uri.parse(api));
      req.headers.set('Accept', 'application/vnd.github+json');
      req.headers.set('User-Agent', 'aile-ile-namaz-app');
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode != 200) return null; // 403 (istek sınırı), 404 vb.: doğrulanamaz
      final body = jsonDecode(await res.transform(utf8.decoder).join().timeout(const Duration(seconds: 10)))
          as Map<String, dynamic>;
      for (final a in (body['assets'] as List? ?? const [])) {
        if ((a as Map)['name'] == m.group(3)) {
          final d = a['digest'] as String?;
          return d != null && d.startsWith('sha256:') ? d.substring(7).toLowerCase() : null;
        }
      }
      return null;
    } catch (_) {
      return null; // kontrol yapılamadı: kurulum yapılmaz (fail-closed)
    } finally {
      client.close();
    }
  }

  /// Yüklü derleme numarası. Android sürüm kodu 5000 + derleme (tek APK, 29 Kasım 2026); eski işlemciye
  /// özel APK'larda "tür×1000 + derleme" idi. Karşılaştırma yalnız derleme numarasıyla (% 1000) yapılır.
  /// Yayın etiketinden derleme numarası (N + 1). Main: v1.0 → 1, v1.10 → 11. Demo: v11.0 → 1.
  /// Yalnızca kendi kanalının etiketi sayılır; eski imzalı yayınlar (v1.0.N, v1.0.N-demo, rN) 0 döner:
  /// yeni anahtarla imzalı uygulamaya güncelleme olarak önerilmez (zaten kurulamaz).
  static int buildOfTag(String tag, {bool? demo}) {
    final major = (demo ?? isDemo) ? '11' : '1';
    final m = RegExp('^v$major\\.(\\d+)\$').firstMatch(tag.trim());
    if (m == null) return 0;
    final p = int.tryParse(m.group(1)!);
    return p == null ? 0 : p + 1;
  }

  static int buildOf(String buildNumber) => (int.tryParse(buildNumber) ?? 0) % 1000;

  static Future<int> currentBuild() async => buildOf((await PackageInfo.fromPlatform()).buildNumber);

  /// Zorunlu güncelleme penceresi (rıza metni yenilenince) için; Ayarlar [installOnRestart] kullanır.
  static Future<void> install(BuildContext context, int version) =>
      isPlay ? _playUpdate(context) : _downloadAndInstall(context, version);

  /// Güncellemeyi seçmiş, uygulamanın yeniden açılmasını bekleyen sürüm (kullanıcı kararı, 12 Ara 2026).
  static const _kPending = 'update.pendingRestart';

  /// Arka planda indirme: 'kimlik|dosya adı' (Android indirme yöneticisi).
  static const _kBg = 'update.bgDownload';
  static const _ch = MethodChannel('aile/exit');

  /// Güncellemeyi arka planda indirmeye başlar; başlatılamazsa false.
  static Future<bool> _startBgDownload(int version) async {
    try {
      final name = 'aile-ile-namaz-$version.apk';
      final id = await _ch.invokeMethod<int>('bgDownload', {
        'url': downloadUrl,
        'name': name,
        'title': t('Aile İle Namaz güncellemesi', 'Aile İle Namaz update'),
      });
      if (id == null) return false;
      await AppSettings.prefs.setString(_kBg, '$id|$name');
      return true;
    } catch (_) {
      return false;
    }
  }

  /// Arka plan indirmesinin durumu: (Android durum kodu, dosya yolu); kayıt yoksa ya da okunamazsa null.
  /// Kodlar: 1 bekliyor, 2 sürüyor, 4 duraklatıldı, 8 bitti, 16 başarısız.
  static Future<(int, String?)?> _bgStatus() async {
    final v = AppSettings.prefs.getString(_kBg);
    if (v == null) return null;
    final i = v.indexOf('|');
    final id = int.tryParse(i < 0 ? v : v.substring(0, i));
    if (id == null) return null;
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('bgDownloadStatus', {'id': id, 'name': i < 0 ? '' : v.substring(i + 1)});
      if (r == null) return null;
      return (r['status'] as int? ?? 16, r['path'] as String?);
    } catch (_) {
      return null;
    }
  }

  /// Arka plan indirmesini ve indirilen dosyayı siler, kaydı temizler.
  static Future<void> _bgClear() async {
    final v = AppSettings.prefs.getString(_kBg);
    if (v == null) return;
    await AppSettings.prefs.remove(_kBg);
    final id = int.tryParse(v.split('|').first);
    if (id == null) return;
    try {
      await _ch.invokeMethod('bgDownloadCancel', {'id': id});
    } catch (_) {}
  }

  /// İndirme sürüyorsa bitmesini bekler (kapatılamayan pencere, "Vazgeç" ile çıkılır). Dönüş: son durum;
  /// "Vazgeç"te (-1, null): indirme sürer, hiçbir şey silinmez.
  static Future<(int, String?)?> _waitBg(BuildContext context) async {
    var cancelled = false;
    var open = true;
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(t('Güncelleme indiriliyor', 'Downloading update')),
          content: Column(mainAxisSize: MainAxisSize.min, children: [
            const LinearProgressIndicator(),
            const SizedBox(height: 10),
            Text(t('İndirme arka planda sürüyor; bitince kurulum ekranı açılacak.',
                'The download is continuing in the background; the installer opens when it finishes.')),
          ]),
          actions: [
            TextButton(
                onPressed: () {
                  cancelled = true;
                  open = false;
                  Navigator.pop(ctx);
                },
                child: Text(t('Vazgeç', 'Cancel'))),
          ],
        ),
      ),
    ));
    (int, String?)? st;
    for (var n = 0; n < 600 && !cancelled; n++) {
      await Future<void>.delayed(const Duration(seconds: 1));
      st = await _bgStatus();
      if (st == null || st.$1 == 8 || st.$1 == 16) break;
    }
    if (open && context.mounted) Navigator.of(context, rootNavigator: true).pop();
    return cancelled ? (-1, null) : st;
  }

  /// İndirilmiş dosyayı doğrular (SHA-256, fail-closed) ve kurulum ekranını açar. Doğrulanamazsa dosya silinir.
  static Future<bool> _installDownloaded(String path) async {
    final file = File(path);
    try {
      if (!await file.exists()) return false;
      final expected = await _expectedSha256(downloadUrl);
      final actual = expected == null ? null : (await sha256.bind(file.openRead()).first).toString();
      if (expected == null || actual != expected) {
        await file.delete();
        return false;
      }
      try {
        if (await _ch.invokeMethod<bool>('installApk', {'path': path}) == true) return true;
      } catch (_) {}
      final r = await OpenFilex.open(path, type: 'application/vnd.android.package-archive');
      return r.type == ResultType.done;
    } catch (e) {
      Log.warn('guncelleme', e);
      return false;
    }
  }

  /// Uygulama açıkken "Güncelle": kurulum yapılmaz. Güncelleme arka planda inmeye başlar, bekleyen kayıtlar
  /// gönderilir ([beforeClose]) ve uygulama kendini yeniden başlatır (olmazsa kapanır); sıfırdan açılışta güncelleme
  /// paneli kapatılamaz biçimde açılır.
  /// Play sürümünde Play'in kendi güncellemesi kullanılır.
  static Future<void> installOnRestart(BuildContext context, int version, {Future<void> Function()? beforeClose}) async {
    if (isPlay || !Platform.isAndroid) return install(context, version);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(t('Güncelleme', 'Update')),
        content: Text(t('Güncelleme arka planda indirilecek; ilerlemesi bildirimlerde görünür. Uygulama şimdi yeniden başlayacak ve güncelleme kurulacak.',
            'The update will download in the background; its progress appears in your notifications. The app will now restart and install the update.')),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: Text(t('Vazgeç', 'Cancel'))),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(t('Yeniden başlat', 'Restart'))),
        ],
      ),
    );
    if (ok != true) return;
    await AppSettings.prefs.setInt(_kPending, version);
    await _startBgDownload(version); // başlatılamazsa yeniden açılışta uygulama içinde indirilir
    try {
      await beforeClose?.call().timeout(const Duration(seconds: 3));
    } catch (_) {} // gönderilemeyenler telefonda bekler, sonra gider
    // Yeniden başlat; olmazsa kapat (kişi yeniden açınca panel gelir)
    try {
      if (await _ch.invokeMethod<bool>('restartApp') == true) return;
    } catch (_) {}
    await SystemNavigator.pop();
  }

  /// Uygulama açılışında bir kez çağrılır. Hata olursa sessizce geçer.
  // ---------- Google Play ----------
  static Future<bool> _playAvailable() async {
    try {
      final info = await InAppUpdate.checkForUpdate();
      return info.updateAvailability == UpdateAvailability.updateAvailable;
    } catch (_) {
      return false;
    }
  }

  /// "Taşındı" penceresinde eski uygulamayı kaldırma düğmesi açık mı (13 Ara 2026, kullanıcı kararı).
  /// Giriş yapmışken gönderilmemiş kayıt ya da Muaf haftası durumu varsa kilitli: kaldırınca kaybolur, eşitleme
  /// gönderebilir. Misafirde ve çıkış yapmış hesabın saklanan kayıtlarında kilit yok (pencere kapanmadığı için
  /// giriş/eşitleme yapılamaz, kişi çıkışsız kalmasın): yalnız uyarı ([atRisk]). Denetim sürerken de kapalı.
  static MoveLock moveLock(
      {required bool checking, required bool guest, required int queue, required bool muafUnsent, required int parked}) {
    final unsent = guest ? 0 : queue + (muafUnsent ? 1 : 0);
    return (canUninstall: !checking && unsent == 0, unsent: unsent, atRisk: parked + (guest ? queue : 0));
  }

  /// Play sayfası çalışan uygulamanın kendi paketine gider (demo ayrı paket: .demo).
  static String playUrl(String packageName) => 'https://play.google.com/store/apps/details?id=$packageName';

  static Future<void> _playUpdate(BuildContext context) async {
    try {
      final info = await InAppUpdate.checkForUpdate();
      if (info.updateAvailability != UpdateAvailability.updateAvailable) return;
      if (info.flexibleUpdateAllowed) {
        // Arka planda iner, bitince uygulama yeniden başlatılarak kurulur
        await InAppUpdate.startFlexibleUpdate();
        await InAppUpdate.completeFlexibleUpdate();
      } else if (info.immediateUpdateAllowed) {
        await InAppUpdate.performImmediateUpdate();
      }
    } catch (_) {
      await launchUrl(Uri.parse(playUrl((await PackageInfo.fromPlatform()).packageName)),
          mode: LaunchMode.externalApplication);
    }
  }

  static Future<void> check(BuildContext context) async {
    if (_checked || !Platform.isAndroid) return;
    _checked = true;
    if (isPlay) {
      if (await _playAvailable() && context.mounted) await _playUpdate(context);
      return;
    }
    try {
      final config = await _fetchConfig() ?? '';
      // Uygulama taşındıysa (Play): güncelleme yerine yeni adrese yönlendiren, kapatılamayan pencere
      final moveUrl = parseMoveUrl(config, channel);
      if (moveUrl != null && await currentBuild() < parseMoveBelow(config, channel)) {
        if (!context.mounted) return;
        await showModalBottomSheet<void>(
          context: context,
          isScrollControlled: true,
          isDismissible: false,
          enableDrag: false,
          backgroundColor: Colors.transparent,
          builder: (ctx) => PopScope(
              canPop: false, child: _UpdateSheet(tag: '', notes: const [], forced: true, moveUrl: moveUrl)),
        );
        return;
      }

      final info = await PackageInfo.fromPlatform();
      final current = buildOf(info.buildNumber);

      final body = await _fetchLatest();
      if (body == null) return;

      final tag = body['tag_name'] as String? ?? '';
      final latest = buildOfTag(tag);
      if (latest > 0 && !isDemo) _tag = tag;
      // Seçilmiş güncelleme kuruldu (ya da artık yok): bekleme kaydı silinir
      final pending = AppSettings.prefs.getInt(_kPending);
      if (pending != null && (current >= pending || latest <= current)) {
        await AppSettings.prefs.remove(_kPending);
        await _bgClear(); // kalmış indirme ve dosyası silinir (kurulduysa yer kaplamasın)
      }
      if (latest <= current) return;
      // Rıza metni güncellemesi bekliyorsa güncellemeyi rıza penceresi sunar (iki pencere üst üste çıkmasın)
      if (Kvkk.updateRequired) return;

      final notes = notesOf(body['body'] as String?);
      // Bu sürüm artık desteklenmiyorsa (ör. gizlilik metni / güvenlik değişikliği) "Sonra" gösterilmez
      // Kişi uygulama açıkken "Güncelle"yi seçip kapattıysa açılışta panel kapatılamaz (12 Ara 2026)
      final unsupported = current < parseMinBuild(config);
      final chosen = !unsupported && AppSettings.prefs.getInt(_kPending) != null;
      final forced = unsupported || chosen;
      if (!context.mounted) return;
      final ok = await showModalBottomSheet<bool>(
        context: context,
        isScrollControlled: true, // küçük ekran / büyük yazıda kart yüksekliği içerikle sınırlı kalsın
        isDismissible: !forced,
        enableDrag: !forced,
        backgroundColor: Colors.transparent,
        builder: (ctx) =>
            PopScope(canPop: !forced, child: _UpdateSheet(tag: tag, notes: notes, forced: forced, chosen: chosen)),
      );
      if (ok == true && context.mounted) {
        // Arka planda indirildiyse doğrulanıp kurulur; sürüyorsa bitmesi beklenir (iptal edilmez, yeniden indirilmez).
        // Başarısızsa ya da yoksa uygulama içinde indirilir.
        if (chosen) {
          var st = await _bgStatus();
          if (st != null && (st.$1 == 1 || st.$1 == 2 || st.$1 == 4) && context.mounted) st = await _waitBg(context);
          final path = st?.$2;
          if (st != null && st.$1 == 8 && path != null && await _installDownloaded(path)) return;
          if (st != null && st.$1 == -1) return; // Vazgeç: indirme sürer, sonraki açılışta yine sorulur
          if (st != null && st.$1 != 8 && st.$1 != 16) return; // hâlâ sürüyor (bekleme süresi doldu): sonra yine sorulur
          await _bgClear();
        }
        if (context.mounted) await _downloadAndInstall(context, latest);
      }
    } catch (_) {
      // İnternet yoksa vb. sessizce geç.
    }
  }

  static Future<void> _downloadAndInstall(BuildContext context, int version) async {
    final progress = ValueNotifier<double?>(null);
    var cancelled = false;
    // İlerleme penceresi geri tuşuyla kapanmaz (PopScope); her yolda yalnızca bir kez, bu fonksiyonla kapatılır.
    // (maybePop bu pencereyi kapatamaz; hata durumunda pencere ekranda asılı kalıyordu.)
    var dialogOpen = true;
    void closeDialog() {
      if (!dialogOpen) return;
      dialogOpen = false;
      if (context.mounted) Navigator.of(context, rootNavigator: true).pop();
    }

    // İlerleme penceresi
    unawaited(showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => PopScope(
        canPop: false,
        child: AlertDialog(
          title: Text(t('Güncelleniyor', 'Updating')),
          content: ValueListenableBuilder<double?>(
            valueListenable: progress,
            builder: (_, p, __) => Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                LinearProgressIndicator(value: p),
                const SizedBox(height: 10),
                Text(p == null ? t('İndirme başlıyor…', 'Starting download…') : t('İndiriliyor… %${(p * 100).toStringAsFixed(0)}', 'Downloading… ${(p * 100).toStringAsFixed(0)}%')),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () {
                cancelled = true;
                dialogOpen = false;
                Navigator.pop(ctx);
              },
              child: Text(t('Vazgeç', 'Cancel')),
            ),
          ],
        ),
      ),
    ));

    final client = HttpClient();
    var verified = false; // SHA-256 doğrulandı mı
    File? apk; // hata olursa doğrulanmamış (yarım) dosya silinir
    try {
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/aile-ile-namaz-$version.apk');
      apk = file;

      // Tek genel APK (29 Kasım 2026): siteden inen dosyanın aynısı, her telefona güncelleme olarak kurulur.
      final req = await client.getUrl(Uri.parse(downloadUrl));
      req.headers.set('User-Agent', 'aile-ile-namaz-app');
      final res = await req.close().timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) throw HttpException('HTTP ${res.statusCode}');

      final total = res.contentLength;
      var received = 0;
      final sink = file.openWrite();
      try {
        await for (final chunk in res) {
          if (cancelled) break;
          sink.add(chunk);
          received += chunk.length;
          if (total > 0) progress.value = received / total;
        }
      } finally {
        await sink.close();
      }
      client.close();
      if (cancelled) {
        if (await file.exists()) await file.delete();
        return;
      }

      // Bütünlük (fail-closed): GitHub'ın yayınladığı SHA-256 alınamazsa ya da uyuşmazsa kurulum yapılmaz,
      // tarayıcıdan indirmeye de düşülmez (doğrulanmamış dosya hiçbir yoldan kurulmasın).
      final expected = await _expectedSha256(downloadUrl);
      final actual = expected == null ? null : (await sha256.bind(file.openRead()).first).toString();
      if (expected == null || actual != expected) {
        if (await file.exists()) await file.delete();
        closeDialog();
        if (context.mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            duration: const Duration(seconds: 6),
            content: Text(expected == null
                ? t('Güncelleme doğrulanamadı (bağlantı). Biraz sonra tekrar dene.', 'Could not verify the update (connection). Try again a bit later.')
                : t('İndirilen dosya doğrulanamadı (bozuk ya da değiştirilmiş). Kurulmadı; tekrar dene.', 'The downloaded file could not be verified (corrupt or modified). It was not installed; try again.')),
          ));
        }
        return;
      }
      if (cancelled) {
        // Doğrulama sürerken "Vazgeç"e basıldı: kurulum açılmaz
        if (await file.exists()) await file.delete();
        return;
      }
      verified = true;

      closeDialog();

      // Android'in "Bu uygulamayı güncellemek istiyor musunuz?" ekranı.
      // Önce kendi yöntemimiz: kurulum ayrı görevde açılır, eski pencere kapanır (çift kopya olmaz).
      try {
        final ok = await const MethodChannel('aile/exit').invokeMethod<bool>('installApk', {'path': file.path});
        if (ok == true) return;
      } catch (_) {}
      final result = await OpenFilex.open(
        file.path,
        type: 'application/vnd.android.package-archive',
      );
      if (result.type != ResultType.done) {
        throw Exception(result.message);
      }
    } catch (e) {
      client.close(force: true);
      Log.warn('guncelleme', e);
      closeDialog();
      if (!verified) {
        try {
          if (apk != null && await apk.exists()) await apk.delete();
        } catch (_) {}
      }
      if (context.mounted && !cancelled) {
        // Tarayıcıdan indirmeye düşülmez: tarayıcının indireceği dosya burada doğrulanmış dosya olmaz.
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
          duration: const Duration(seconds: 6),
          content: Text(verified
              ? t('Kurulum ekranı açılamadı. "Bilinmeyen uygulamaları yükle" iznini verip tekrar dene.', 'Could not open the installer. Allow "Install unknown apps" and try again.')
              : t('Güncelleme indirilemedi. İnternet bağlantını kontrol edip tekrar dene.', 'Could not download the update. Check your internet connection and try again.')),
        ));
      }
    } finally {
      progress.dispose();
    }
  }
}

/// "Yeni güncelleme var" kartı: alttan açılır; sürüm rozeti ve madde madde yenilikler.
class _UpdateSheet extends StatelessWidget {
  const _UpdateSheet({required this.tag, required this.notes, required this.forced, this.moveUrl, this.chosen = false});

  final String tag;
  final List<String> notes;
  final bool forced;

  /// Kişi güncellemeyi uygulama açıkken seçti (kapatıp yeniden açtı): "desteklenmiyor" yerine kendi seçimi yazılır.
  final bool chosen;

  /// Doluysa uygulama taşındı: notlar yerine [_MovePanel] (adımlar, kaldır + Play düğmesi), pencere kapanmaz.
  final String? moveUrl;

  @override
  Widget build(BuildContext context) {
    final items = notes.isEmpty ? [t('Hata düzeltmeleri ve iyileştirmeler', 'Bug fixes and improvements')] : notes;
    return SafeArea(
      top: false,
      child: Container(
        constraints: BoxConstraints(maxHeight: MediaQuery.sizeOf(context).height * 0.85),
        decoration: const BoxDecoration(
          color: AppColors.white,
          borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Container(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 18),
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                colors: [AppColors.emeraldLight, AppColors.emeraldDark],
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
              ),
            ),
            child: Column(children: [
              Container(
                width: 36,
                height: 4,
                decoration: BoxDecoration(
                  color: Colors.white.withValues(alpha: forced ? 0 : 0.4),
                  borderRadius: BorderRadius.circular(2),
                ),
              ),
              const SizedBox(height: 14),
              Row(children: [
                Container(
                  width: 48,
                  height: 48,
                  decoration: const BoxDecoration(color: AppColors.goldContainer, shape: BoxShape.circle),
                  child: Icon(forced ? Icons.priority_high_rounded : Icons.auto_awesome, color: AppColors.gold, size: 26),
                ),
                const SizedBox(width: 14),
                Expanded(
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Text(
                      moveUrl != null
                          ? t('Uygulama taşındı', 'The app has moved')
                          : forced
                              ? t('Güncelleme gerekli', 'Update required')
                              : t('Yeni güncelleme var', 'New update available'),
                      style: const TextStyle(color: AppColors.white, fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 2),
                    const Text('Aile ile Namaz',
                        style: TextStyle(color: AppColors.onCardMuted, fontSize: 12.5)),
                  ]),
                ),
                if (tag.isNotEmpty)
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                    decoration: BoxDecoration(
                      color: AppColors.goldContainer,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: AppColors.gold),
                    ),
                    child: Text(tag,
                        style: const TextStyle(color: Color(0xFF78350F), fontSize: 12, fontWeight: FontWeight.bold)),
                  ),
              ]),
            ]),
          ),
          if (moveUrl != null)
            _MovePanel(url: moveUrl!)
          else ...[
          Flexible(
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                if (forced)
                  Container(
                    margin: const EdgeInsets.only(bottom: 14),
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(color: AppColors.goldContainer, borderRadius: BorderRadius.circular(12)),
                    child: Text(
                      chosen
                          ? t('Güncellemeyi seçtin. Devam etmek için güncellemeyi kur.',
                              'You chose to update. Please install the update to continue.')
                          : t('Bu sürüm artık desteklenmiyor. Devam etmek için uygulamayı güncelle.',
                              'This version is no longer supported. Please update the app to continue.'),
                      style: const TextStyle(color: Color(0xFF78350F), fontSize: 13, height: 1.35),
                    ),
                  ),
                Text(t('BU GÜNCELLEMEDE', "WHAT'S NEW"),
                    style: const TextStyle(
                        color: AppColors.textMuted, fontSize: 11.5, fontWeight: FontWeight.bold, letterSpacing: 1.2)),
                const SizedBox(height: 10),
                for (final n in items) _NoteRow(n),
              ]),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
            child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.emerald,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: () => Navigator.pop(context, true),
                icon: const Icon(Icons.system_update, size: 20),
                label: Text(t('Güncelle', 'Update'), style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              ),
              if (!forced)
                TextButton(
                  onPressed: () => Navigator.pop(context, false),
                  child: Text(t('Sonra', 'Later'), style: const TextStyle(color: AppColors.textSecondary)),
                ),
            ]),
          ),
          ],
        ]),
      ),
    );
  }
}

/// "Uygulama taşındı" gövdesi (13 Ara 2026, kullanıcı kararı): 3 adım, eşitleme durumu ve kaldır + Play düğmesi.
/// Play sürümünün kodu telefondaki GitHub kodundan küçük olduğu için Play eskisinin üstüne kuramaz: önce eski
/// uygulama kaldırılır. Kaldırma, gönderilmemiş kayıt varken kilitlidir ([UpdateChecker.moveLock]).
/// Pencere kapanmaz: kişi kaldırma onayında "İptal" derse ya da Play'den dönerse yine burada olur.
class _MovePanel extends StatefulWidget {
  const _MovePanel({required this.url});

  final String url;

  @override
  State<_MovePanel> createState() => _MovePanelState();
}

class _MovePanelState extends State<_MovePanel> {
  bool _checking = true;
  StreamSubscription<Object?>? _auth;

  @override
  void initState() {
    super.initState();
    LocalStore.queueChanged.addListener(_changed);
    // Açılışta oturum birkaç saniye geç yüklenebilir: yüklenince misafir metni kalkar, yeniden eşitlenir
    _auth = supa.auth.onAuthStateChange.listen((_) => unawaited(_sync()), onError: (_) {});
    unawaited(_sync());
  }

  @override
  void dispose() {
    LocalStore.queueChanged.removeListener(_changed);
    _auth?.cancel();
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  /// Bekleyen kayıtları ve Muaf haftası durumunu göndermeyi dener (en fazla 20 sn), sonra yeniden sayılır.
  Future<void> _sync() async {
    if (mounted) setState(() => _checking = true);
    try {
      await Future.wait([Repo.syncNowCount(), Repo.pushMuafIfUnsent()]).timeout(const Duration(seconds: 20));
    } catch (_) {}
    if (mounted) setState(() => _checking = false);
  }

  MoveLock get _lock => UpdateChecker.moveLock(
      checking: _checking,
      guest: isGuest,
      queue: LocalStore.pendingCount,
      muafUnsent: Repo.muafUnsent,
      parked: LocalStore.parkedTotal);

  Future<void> _openPlay() => launchUrl(Uri.parse(widget.url), mode: LaunchMode.externalApplication);

  /// Basınca yeniden eşitlenir ve sayılır (açılışın ilk saniyelerinde oturum henüz yüklenmemiş olabilir).
  /// Play sayfası ve kaldırma onayı tek yerel çağrıda açılır; olmazsa yalnız Play açılır.
  Future<void> _uninstall() async {
    await _sync();
    if (!mounted || !_lock.canUninstall) return;
    var ok = false;
    try {
      ok = await const MethodChannel('aile/exit').invokeMethod<bool>('openStoreAndUninstall', {'url': widget.url}) ??
          false;
    } catch (_) {}
    if (!ok) await _openPlay();
  }

  Widget _box(Color bg, Widget child) => Container(
        width: double.infinity,
        margin: const EdgeInsets.only(bottom: 12),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(color: bg, borderRadius: BorderRadius.circular(12)),
        child: child,
      );

  @override
  Widget build(BuildContext context) {
    final l = _lock;
    final guest = isGuest;
    final locked = l.unsent > 0;
    const brown = Color(0xFF78350F);
    final steps = [
      t('Bu eski uygulamayı kaldırın (telefon onay soracak).', 'Uninstall this old app (your phone will ask to confirm).'),
      t('Açılan Play sayfasında Yükle\'ye basın.', 'Tap Install on the Play page that opens.'),
      t('Aynı Google hesabıyla giriş yapın.', 'Sign in with the same Google account.'),
    ];
    return Flexible(
      child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Flexible(
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 4),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              _box(
                AppColors.goldContainer,
                Text.rich(
                  TextSpan(children: [
                    TextSpan(
                        text: t('Aile ile Namaz artık Google Play\'de. Bu sürüm kapatıldı; devam etmek için yeni sürümü '
                            'Play\'den kurun. ',
                            'Aile ile Namaz is now on Google Play. This version has been retired; install the new '
                            'version from Play to continue. ')),
                    TextSpan(
                      text: guest
                          ? t('Misafir kayıtlarınız yalnız bu telefonda; kaldırınca silinir.',
                              'Your guest records are only on this phone; they are deleted when you uninstall.')
                          : t('Verileriniz sunucuda durur, silinmez.', 'Your data stays on the server and is not deleted.'),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ]),
                  style: const TextStyle(color: brown, fontSize: 13, height: 1.35),
                ),
              ),
              for (final (i, s) in steps.indexed)
                Padding(
                  padding: const EdgeInsets.only(bottom: 8),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    Container(
                      width: 22,
                      height: 22,
                      alignment: Alignment.center,
                      decoration: const BoxDecoration(color: AppColors.emeraldContainer, shape: BoxShape.circle),
                      child: Text('${i + 1}',
                          style: const TextStyle(color: AppColors.emerald, fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                        child: Text(s, style: const TextStyle(color: AppColors.textPrimary, fontSize: 13.5, height: 1.35))),
                  ]),
                ),
              const SizedBox(height: 4),
              if (_checking)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Row(children: [
                    const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                    const SizedBox(width: 10),
                    Text(t('Kayıtlar denetleniyor…', 'Checking your records…'),
                        style: const TextStyle(color: AppColors.textSecondary, fontSize: 13)),
                  ]),
                )
              else if (locked)
                _box(
                  AppColors.missed.withValues(alpha: 0.1),
                  Text(
                      t('${l.unsent} kayıt henüz sunucuya gitmedi. İnternete bağlanın; eşitlenince kaldırma düğmesi açılır.',
                          '${l.unsent} records have not reached the server yet. Connect to the internet; the uninstall '
                          'button turns on once they sync.'),
                      style: const TextStyle(color: AppColors.missed, fontSize: 13, height: 1.35)),
                )
              else if (!guest)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(t('✓ Tüm kayıtlarınız sunucuya eşitlendi', '✓ All your records are synced to the server'),
                      style: const TextStyle(color: AppColors.emerald, fontSize: 13, fontWeight: FontWeight.w600)),
                ),
              if (l.atRisk > 0)
                _box(
                  AppColors.missed.withValues(alpha: 0.1),
                  Text(
                      t('Bu telefonda gönderilmemiş ${l.atRisk} kayıt var; kaldırırsanız kaybolur.',
                          'This phone has ${l.atRisk} unsent records; they are lost if you uninstall.'),
                      style: const TextStyle(color: AppColors.missed, fontSize: 13, height: 1.35)),
                ),
            ]),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 12),
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            OutlinedButton.icon(
              style: OutlinedButton.styleFrom(
                foregroundColor: AppColors.missed,
                side: BorderSide(color: l.canUninstall ? AppColors.missed : AppColors.cardBorder, width: 1.5),
                minimumSize: const Size.fromHeight(48),
                shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
              ),
              onPressed: l.canUninstall ? _uninstall : null,
              icon: const Icon(Icons.delete_outline, size: 20),
              label: Text(t('Eski uygulamayı kaldır ve Play\'i aç', 'Uninstall the old app and open Play'),
                  textAlign: TextAlign.center, style: const TextStyle(fontSize: 14.5, fontWeight: FontWeight.w600)),
            ),
            // Play yalnız kırmızı düğmeyle açılır (14 Ara 2026, kullanıcı kararı); kilitliyken yalnız "Tekrar eşitle"
            if (locked) ...[
              const SizedBox(height: 8),
              FilledButton.icon(
                style: FilledButton.styleFrom(
                  backgroundColor: AppColors.emerald,
                  minimumSize: const Size.fromHeight(48),
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
                ),
                onPressed: _checking ? null : _sync,
                icon: const Icon(Icons.sync, size: 20),
                label: Text(t('Tekrar eşitle', 'Sync again'),
                    style: const TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(t('Kaldırırsanız eşitlenmemiş kayıtlar kaybolur', 'Unsynced records are lost if you uninstall'),
                    textAlign: TextAlign.center, style: const TextStyle(color: AppColors.textMuted, fontSize: 12)),
              ),
            ],
          ]),
        ),
      ]),
    );
  }
}

class _NoteRow extends StatelessWidget {
  const _NoteRow(this.note);

  final String note;

  @override
  Widget build(BuildContext context) {
    final (lead, text) = UpdateChecker.splitLead(note);
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Container(
          width: 34,
          height: 34,
          alignment: Alignment.center,
          decoration: BoxDecoration(color: AppColors.emeraldContainer, borderRadius: BorderRadius.circular(10)),
          child: lead.isEmpty
              ? const Icon(Icons.check_rounded, color: AppColors.emerald, size: 20)
              : Text(lead, style: const TextStyle(fontSize: 17)),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Padding(
            padding: const EdgeInsets.only(top: 7),
            child: Text(text, style: const TextStyle(color: AppColors.textPrimary, fontSize: 14, height: 1.35)),
          ),
        ),
      ]),
    );
  }
}
