package com.bilkil53.aile_ile_namaz

import android.app.ActivityManager
import android.app.DownloadManager
import android.os.Environment
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.hardware.Sensor
import android.hardware.SensorEvent
import android.hardware.SensorEventListener
import android.hardware.SensorManager
import android.os.Handler
import android.os.Looper
import androidx.core.content.FileProvider
import android.os.Build
import android.os.PowerManager
import android.provider.Settings
import android.net.Uri
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.security.MessageDigest

/// Android 11+ uygulamanın son kapanma sebebini (bellek, çökme, donma…) kaydeder;
/// çökme kod satırlarını (App.kt'nin yazdığı dosya) okur.
/// Uygulama bir sonraki açılışta bunları okuyup raporlar.
class MainActivity : FlutterActivity() {
    private fun crashFile() = File(filesDir, "last_crash.txt")

    /// Uygulamayı imzalayan sertifikaların SHA-256 parmak izleri (küçük harf, iki nokta yok, virgülle).
    /// keytool'un verdiği SHA256 ile aynıdır. İmza geçmişindeki (anahtar yenileme) bütün sertifikalar
    /// döner: anahtar ileride yenilenirse kontrol herkesi kilitlemesin. Yeniden imzalanmış bir kopyanın
    /// geçmişinde bizim anahtarımız olmaz.
    private fun signatureSha256(): String? {
        return try {
            val pm = packageManager
            val certs = if (Build.VERSION.SDK_INT >= 28) {
                val info = pm.getPackageInfo(packageName, PackageManager.GET_SIGNING_CERTIFICATES)
                val s = info.signingInfo ?: return null
                if (s.hasMultipleSigners()) s.apkContentsSigners else s.signingCertificateHistory
            } else {
                @Suppress("DEPRECATION")
                pm.getPackageInfo(packageName, PackageManager.GET_SIGNATURES).signatures
            } ?: return null
            if (certs.isEmpty()) return null
            certs.joinToString(",") { c ->
                MessageDigest.getInstance("SHA-256").digest(c.toByteArray()).joinToString("") { "%02x".format(it) }
            }
        } catch (t: Throwable) { null }
    }

    private var headingListener: SensorEventListener? = null

    private fun stopHeading() {
        val l = headingListener ?: return
        (getSystemService(Context.SENSOR_SERVICE) as SensorManager).unregisterListener(l)
        headingListener = null
    }

    // Etkinlik kapanırken Dart aboneliği iptal etmeden giderse sensör açık kalmasın (pil)
    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        stopHeading()
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // Kıble pusulasının ana kaynağı: Android'in jiroskop + manyetometre birleşik yön sensörü.
        // {"h": derece} telefonun baktığı yön (manyetik kuzeye göre); {"a": 0..3} manyetometrenin
        // Android'in bildirdiği kalibrasyon durumu (0 güvenilmez, 1 düşük, 2 orta, 3 yüksek).
        // Birleşik sensör yoksa yalnız "a" gelir; yön Dart'ta ivme + manyetometreden hesaplanır.
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, "aile/heading").setStreamHandler(object : EventChannel.StreamHandler {
            override fun onListen(arguments: Any?, events: EventChannel.EventSink) {
                stopHeading()
                val sm = getSystemService(Context.SENSOR_SERVICE) as SensorManager
                val rot = sm.getDefaultSensor(Sensor.TYPE_ROTATION_VECTOR)
                val mag = sm.getDefaultSensor(Sensor.TYPE_MAGNETIC_FIELD)
                val r = FloatArray(9)
                val o = FloatArray(3)
                var acc = -1
                val l = object : SensorEventListener {
                    override fun onSensorChanged(e: SensorEvent) {
                        if (e.sensor.type == Sensor.TYPE_MAGNETIC_FIELD) {
                            if (e.accuracy != acc) { acc = e.accuracy; events.success(mapOf("a" to acc)) }
                            return
                        }
                        // Bazı cihazlarda 4'ten fazla değer getRotationMatrixFromVector'ı bozar
                        SensorManager.getRotationMatrixFromVector(r, if (e.values.size > 4) e.values.copyOf(4) else e.values)
                        SensorManager.getOrientation(r, o)
                        events.success(mapOf("h" to (Math.toDegrees(o[0].toDouble()) + 360) % 360))
                    }
                    override fun onAccuracyChanged(s: Sensor?, a: Int) {
                        if (s?.type == Sensor.TYPE_MAGNETIC_FIELD && a != acc) { acc = a; events.success(mapOf("a" to acc)) }
                    }
                }
                headingListener = l
                if (rot != null) sm.registerListener(l, rot, SensorManager.SENSOR_DELAY_UI)
                if (mag != null) sm.registerListener(l, mag, SensorManager.SENSOR_DELAY_NORMAL)
            }
            override fun onCancel(arguments: Any?) = stopHeading()
        })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "aile/exit").setMethodCallHandler { call, result ->
            if (call.method == "signatureSha256") { result.success(signatureSha256()); return@setMethodCallHandler }
            // Pil tasarrufu muafiyeti: Android uygulamayı uyutmuyor mu?
            if (call.method == "batteryIgnored") {
                val pm = getSystemService(Context.POWER_SERVICE) as PowerManager
                result.success(pm.isIgnoringBatteryOptimizations(packageName)); return@setMethodCallHandler
            }
            // Pil optimizasyonu listesi (izin istemeden ayar sayfası; Play kuralına uygun)
            if (call.method == "openBatterySettings") {
                try {
                    startActivity(Intent(Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (_: Throwable) {
                    try {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                    } catch (_: Throwable) {}
                }
                result.success(true); return@setMethodCallHandler
            }
            if (call.method == "openNotificationSettings") {
                try {
                    startActivity(Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, packageName).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (_: Throwable) {}
                result.success(true); return@setMethodCallHandler
            }
            // Güncellemeyi arka planda indirme (kullanıcı kararı, 12 Ara 2026): Android'in indirme yöneticisi indirir,
            // bildirim çubuğunda ilerleme görünür; uygulama kapansa da sürer. Dosya uygulamanın kendi klasörüne
            // iner (izin gerekmez); kurulumdan önce Dart tarafında SHA-256 ile doğrulanır.
            if (call.method == "bgDownload") {
                val id: Long? = try {
                    val name = call.argument<String>("name")!!
                    val dir = getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
                    File(dir, name).delete()
                    val req = DownloadManager.Request(Uri.parse(call.argument<String>("url")!!))
                        .setTitle(call.argument<String>("title") ?: "Aile İle Namaz")
                        // Yalnız ilerleme: "bitti" bildirimi dosyayı doğrulamadan açmasın, kurulum yalnız uygulamadan
                        .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE)
                        .setDestinationInExternalFilesDir(this, Environment.DIRECTORY_DOWNLOADS, name)
                        .addRequestHeader("User-Agent", "aile-ile-namaz-app")
                    val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                    dm.enqueue(req)
                } catch (t: Throwable) { null }
                result.success(id)
                return@setMethodCallHandler
            }
            if (call.method == "bgDownloadStatus") {
                // Tek cevap: önce hesaplanır, sonra bir kez gönderilir
                val reply: Any? = try {
                    val id = (call.argument<Number>("id")!!).toLong()
                    val dm = getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager
                    dm.query(DownloadManager.Query().setFilterById(id)).use { c ->
                        if (!c.moveToFirst()) null else {
                            val st = c.getInt(c.getColumnIndexOrThrow(DownloadManager.COLUMN_STATUS))
                            val name = call.argument<String>("name") ?: ""
                            val path = File(getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS), name).absolutePath
                            mapOf("status" to st, "path" to path)
                        }
                    }
                } catch (t: Throwable) { null }
                result.success(reply)
                return@setMethodCallHandler
            }
            if (call.method == "bgDownloadCancel") {
                try {
                    val id = (call.argument<Number>("id")!!).toLong()
                    (getSystemService(Context.DOWNLOAD_SERVICE) as DownloadManager).remove(id)
                } catch (_: Throwable) {}
                result.success(true); return@setMethodCallHandler
            }
            // Güncellemeyi seçince uygulama kendini yeniden başlatır (kullanıcı kararı, 12 Ara 2026): yeni görevde
            // açılış etkinliği başlatılır, eski süreç kapanır; Dart tarafı sıfırdan açılır ve güncelleme paneli gelir.
            if (call.method == "restartApp") {
                val i = packageManager.getLaunchIntentForPackage(packageName)
                if (i == null) { result.success(false); return@setMethodCallHandler }
                i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TASK)
                result.success(true)
                // Süreç öldürülmez (kayıtlar diske insin, çıkış "çökme" sayılmasın): eski görev kapanır, yeni etkinlik
                // yeni Flutter motoruyla açılır ve Dart sıfırdan başlar
                Handler(Looper.getMainLooper()).postDelayed({
                    try { startActivity(i) } catch (_: Throwable) {}
                    finishAffinity()
                }, 300)
                return@setMethodCallHandler
            }
            // Uygulama Play'e taşındı (13 Ara 2026): önce Play sayfası, hemen ardından bu paketin kaldırma onayı
            // aynı çağrıda başlatılır (etkinlik öndeyken; arka plana düşünce Android ikinci başlatmayı engelleyebilir).
            // Etkinlik kapatılmaz: kişi "İptal" derse "taşındı" penceresine geri döner. Dönüş: kaldırma onayı açıldı mı.
            if (call.method == "openStoreAndUninstall") {
                try {
                    startActivity(Intent(Intent.ACTION_VIEW, Uri.parse(call.argument<String>("url")!!)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
                } catch (_: Throwable) {}
                val ok = try {
                    startActivity(Intent(Intent.ACTION_DELETE, Uri.parse("package:$packageName")))
                    true
                } catch (_: Throwable) { false }
                result.success(ok)
                return@setMethodCallHandler
            }
            if (call.method == "installApk") {
                // Güncelleme: kurulum ekranı ayrı görevde açılır, uygulamanın eski penceresi
                // son kullanılanlardan kaldırılır. Böylece kurulum sonrası "Aç" denince tek kopya kalır.
                try {
                    val f = File(call.argument<String>("path")!!)
                    val uri = FileProvider.getUriForFile(this, "$packageName.aileupdate", f)
                    val i = Intent(Intent.ACTION_VIEW).apply {
                        setDataAndType(uri, "application/vnd.android.package-archive")
                        addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }
                    startActivity(i)
                    result.success(true)
                    Handler(Looper.getMainLooper()).postDelayed({ finishAndRemoveTask() }, 700)
                } catch (t: Throwable) { result.success(false) }
                return@setMethodCallHandler
            }
            if (call.method != "lastExit") { result.notImplemented(); return@setMethodCallHandler }
            var trace = ""
            try {
                val f = crashFile()
                if (f.exists()) { trace = f.readText(); f.delete() }
            } catch (_: Throwable) {}
            if (Build.VERSION.SDK_INT < 30) {
                result.success(if (trace.isEmpty()) null else mapOf("reason" to 4, "time" to 0L, "desc" to "", "rssKb" to 0L, "importance" to 1000, "trace" to trace))
                return@setMethodCallHandler
            }
            try {
                val am = getSystemService(Context.ACTIVITY_SERVICE) as ActivityManager
                val list = am.getHistoricalProcessExitReasons(packageName, 0, 1)
                if (list.isEmpty()) result.success(null) else {
                    val e = list[0]
                    result.success(mapOf(
                        "reason" to e.reason,
                        "time" to e.timestamp,
                        "desc" to (e.description ?: ""),
                        "rssKb" to e.rss,
                        "importance" to e.importance,
                        "trace" to trace,
                    ))
                }
            } catch (t: Throwable) { result.success(null) }
        }
    }
}
