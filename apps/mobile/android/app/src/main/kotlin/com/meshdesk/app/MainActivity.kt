package com.meshdesk.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.OpenableColumns
import android.provider.Settings
import androidx.core.app.ActivityCompat
import androidx.core.app.NotificationCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.NetworkInterface

class MainActivity : FlutterActivity() {
    private val reqPickImage = 4102
    private val reqNotifyPerm = 4103
    private val reqAudioPerm = 4104
    private var pendingPickResult: MethodChannel.Result? = null
    private var pendingAudioPermResult: MethodChannel.Result? = null
    private val voice by lazy { VoiceController(this) }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureNotifyChannel()
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.meshdesk.app/device_info")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceInfo" -> result.success(collectDeviceInfo())
                    "getAppVersion" -> result.success(readAppVersion())
                    "getCacheDir" -> result.success(cacheDir.absolutePath)
                    "installApk" -> {
                        val path = call.argument<String>("path") ?: ""
                        try {
                            installApkFile(path)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("INSTALL_ERR", e.message, null)
                        }
                    }
                    "pickImage" -> startPickImage(result)
                    "showNotification" -> {
                        val title = call.argument<String>("title") ?: "MeshDesk"
                        val body = call.argument<String>("body") ?: ""
                        val important = call.argument<Boolean>("important") ?: false
                        showTaskNotification(title, body, important)
                        result.success(true)
                    }
                    "requestAudioPermission" -> requestAudioPermission(result)
                    "startRecording" -> {
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                            result.error("NO_PERMISSION", "Microphone permission required", null)
                        } else {
                            try {
                                result.success(voice.startRecording())
                            } catch (e: Exception) {
                                result.error("REC_ERR", e.message, null)
                            }
                        }
                    }
                    "stopRecording" -> {
                        try {
                            result.success(voice.stopRecording())
                        } catch (e: Exception) {
                            result.error("REC_ERR", e.message, null)
                        }
                    }
                    "cancelRecording" -> {
                        voice.cancelRecording()
                        result.success(true)
                    }
                    "getRecordingLevel" -> result.success(voice.getRecordingLevel())
                    "isSpeaking" -> result.success(voice.isSpeaking())
                    "speakText" -> {
                        val text = call.argument<String>("text") ?: ""
                        val lang = call.argument<String>("lang") ?: "zh"
                        val rate = (call.argument<Number>("rate")?.toFloat()) ?: 1.0f
                        voice.speakText(text, lang, rate) { res ->
                            result.success(res)
                        }
                    }
                    "openTtsSettings" -> {
                        try {
                            val intent = Intent("com.android.settings.TTS_SETTINGS").apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "stopSpeaking" -> {
                        voice.stopSpeaking()
                        result.success(true)
                    }
                    "isHeadsetAudioConnected" -> result.success(voice.isHeadsetAudioConnected())
                    else -> result.notImplemented()
                }
            }
    }

    private fun requestAudioPermission(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED) {
            result.success(true)
            return
        }
        pendingAudioPermResult?.success(false)
        pendingAudioPermResult = result
        ActivityCompat.requestPermissions(this, arrayOf(Manifest.permission.RECORD_AUDIO), reqAudioPerm)
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == reqAudioPerm) {
            val cb = pendingAudioPermResult
            pendingAudioPermResult = null
            val granted = grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED
            cb?.success(granted)
        }
    }

    override fun onDestroy() {
        voice.dispose()
        super.onDestroy()
    }

    private fun startPickImage(result: MethodChannel.Result) {
        pendingPickResult?.success(null)
        pendingPickResult = result
        val intent = Intent(Intent.ACTION_GET_CONTENT).apply {
            type = "image/*"
            addCategory(Intent.CATEGORY_OPENABLE)
        }
        startActivityForResult(Intent.createChooser(intent, "选择图片"), reqPickImage)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != reqPickImage) return
        val cb = pendingPickResult ?: return
        pendingPickResult = null
        if (resultCode != Activity.RESULT_OK || data?.data == null) {
            cb.success(null)
            return
        }
        val uri: Uri = data.data!!
        try {
            val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            if (bytes == null || bytes.isEmpty()) {
                cb.success(null)
                return
            }
            if (bytes.size > 8 * 1024 * 1024) {
                cb.error("TOO_LARGE", "图片超过 8MB 限制", null)
                return
            }
            cb.success(mapOf("name" to queryFileName(uri), "bytes" to bytes))
        } catch (e: Exception) {
            cb.error("READ_ERR", e.message, null)
        }
    }

    private fun queryFileName(uri: Uri): String {
        return try {
            contentResolver.query(uri, null, null, null, null)?.use { c ->
                val idx = c.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0 && c.moveToFirst()) c.getString(idx) else "image.png"
            } ?: "image.png"
        } catch (_: Exception) {
            "image.png"
        }
    }

    private fun ensureNotifyChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val nm = getSystemService(NotificationManager::class.java)
            val normal = NotificationChannel(
                "meshdesk_tasks",
                "任务状态通知",
                NotificationManager.IMPORTANCE_DEFAULT,
            )
            val important = NotificationChannel(
                "meshdesk_important",
                "重要会话结束强提醒",
                NotificationManager.IMPORTANCE_HIGH,
            ).apply {
                enableVibration(true)
                vibrationPattern = longArrayOf(0, 220, 120, 260)
                description = "标记为重要关注的智能体会话完成时横幅弹窗并提示音震动"
            }
            nm?.createNotificationChannel(normal)
            nm?.createNotificationChannel(important)
        }
        if (Build.VERSION.SDK_INT >= 33) {
            val perm = Manifest.permission.POST_NOTIFICATIONS
            if (ContextCompat.checkSelfPermission(this, perm) != PackageManager.PERMISSION_GRANTED) {
                ActivityCompat.requestPermissions(this, arrayOf(perm), reqNotifyPerm)
            }
        }
    }

    private fun showTaskNotification(title: String, body: String, important: Boolean = false) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        val launch = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
        }
        val pi = if (launch != null) {
            PendingIntent.getActivity(this, 0, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        } else null
        val channelId = if (important) "meshdesk_important" else "meshdesk_tasks"
        val builder = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.mipmap.ic_launcher)
            .setContentTitle(title)
            .setContentText(body)
            .setStyle(NotificationCompat.BigTextStyle().bigText(body))
            .setAutoCancel(true)
            .setContentIntent(pi)
        if (important) {
            builder
                .setPriority(NotificationCompat.PRIORITY_HIGH)
                .setCategory(NotificationCompat.CATEGORY_ALARM)
                .setDefaults(NotificationCompat.DEFAULT_ALL)
        }
        getSystemService(NotificationManager::class.java)?.notify((System.currentTimeMillis() % 100000).toInt(), builder.build())
    }

    private fun installApkFile(path: String) {
        val file = File(path)
        if (!file.exists()) throw IllegalStateException("APK 文件不存在")
        val uri = FileProvider.getUriForFile(this, "${applicationContext.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(intent)
    }

    @SuppressLint("HardwareIds")
    private fun collectDeviceInfo(): Map<String, String> {
        val androidId = try {
            Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: ""
        } catch (_: Exception) { "" }
        return mapOf(
            "brand" to (Build.BRAND ?: ""),
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "model" to (Build.MODEL ?: ""),
            "device" to (Build.DEVICE ?: ""),
            "product" to (Build.PRODUCT ?: ""),
            "androidVer" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            "androidId" to androidId,
            "mac" to detectMacAddress(),
            "appVersion" to readAppVersion(),
        )
    }

    @Suppress("DEPRECATION")
    private fun readAppVersion(): String {
        return try {
            val info = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                packageManager.getPackageInfo(
                    packageName,
                    PackageManager.PackageInfoFlags.of(0),
                )
            } else {
                packageManager.getPackageInfo(packageName, 0)
            }
            (info.versionName ?: "").substringBefore('+').trim()
        } catch (_: Exception) {
            ""
        }
    }

    private fun detectMacAddress(): String {
        return try {
            val ifaces = NetworkInterface.getNetworkInterfaces()?.toList() ?: return ""
            for (ni in ifaces) {
                if (ni.isLoopback || !ni.isUp) continue
                val hw = ni.hardwareAddress ?: continue
                if (hw.size != 6) continue
                val hex = hw.joinToString(":") { "%02X".format(it) }
                if (hex != "02:00:00:00:00:00" && hex != "00:00:00:00:00:00") return hex
            }
            ""
        } catch (_: Exception) { "" }
    }
}
