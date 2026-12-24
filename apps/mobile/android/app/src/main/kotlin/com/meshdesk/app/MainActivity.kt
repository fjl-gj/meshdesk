package com.meshdesk.app

import android.Manifest
import android.annotation.SuppressLint
import android.app.Activity
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.ContentValues
import android.content.Intent
import android.content.pm.PackageManager
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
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
    private var deviceChannel: MethodChannel? = null
    private var pendingSessionId: String? = null
    private var netCallback: ConnectivityManager.NetworkCallback? = null
    private var lastTransport: String = ""
    private var lastNetwork: Network? = null
    private var lastValidated = false
    // MethodChannel calls run on the main thread. Replayed turns of one
    // session may all arrive in the same millisecond.
    private var nextNotificationId = System.currentTimeMillis().toInt()
    private val voiceKeys by lazy { VoiceKeyStore(applicationContext) }
    private val voiceDelegate = lazy { VoiceController(this) {
        deviceChannel?.invokeMethod("headsetDisconnected", null)
    } }
    private val voice by voiceDelegate
    private val audioExecutor = java.util.concurrent.Executors.newSingleThreadExecutor()

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        super.onCreate(savedInstanceState)
        captureDeepLinkIntent(intent)
    }

    override fun onResume() {
        super.onResume()
        TaskWatchService.onAppResumed()
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        captureDeepLinkIntent(intent)
    }

    private fun captureDeepLinkIntent(intent: Intent?) {
        val sid = intent?.getStringExtra(TaskWatchService.EXTRA_SESSION_ID)?.trim()
        if (sid.isNullOrEmpty()) return
        pendingSessionId = sid
        intent.removeExtra(TaskWatchService.EXTRA_SESSION_ID)
        deviceChannel?.invokeMethod("openSession", sid)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        ensureNotifyChannel()
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.meshdesk.app/device_info")
        deviceChannel = ch
        registerNetworkWatcher()
        ch.setMethodCallHandler { call, result ->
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
                    "saveToDownloads" -> {
                        val name = call.argument<String>("name") ?: "artifact.bin"
                        val mime = call.argument<String>("mimeType") ?: "application/octet-stream"
                        val bytes = call.argument<ByteArray>("bytes")
                        if (bytes == null || bytes.isEmpty()) {
                            result.error("EMPTY_BYTES", "Empty file content", null)
                        } else {
                            try {
                                result.success(saveFileToDownloads(name, mime, bytes))
                            } catch (e: Exception) {
                                result.error("SAVE_ERR", e.message, null)
                            }
                        }
                    }
                    "showNotification" -> {
                        val title = call.argument<String>("title") ?: "MeshDesk"
                        val body = call.argument<String>("body") ?: ""
                        val important = call.argument<Boolean>("important") ?: false
                        val sessionId = call.argument<String>("sessionId")
                        val deviceId = call.argument<String>("deviceId")
                        val approvalId = call.argument<String>("approvalId")
                        val tag = if (!deviceId.isNullOrBlank() && !approvalId.isNullOrBlank()) {
                            approvalPrefix(deviceId) + approvalId
                        } else null
                        showTaskNotification(title, body, important, sessionId, tag,
                            call.argument<Number>("expiresAt")?.toLong())
                        result.success(true)
                    }
                    "syncApprovalNotifications" -> {
                        val deviceId = call.argument<String>("deviceId")
                        val pending = call.argument<List<String>>("pending")
                        if (!deviceId.isNullOrBlank() && pending != null) {
                            val prefix = approvalPrefix(deviceId)
                            val manager = getSystemService(NotificationManager::class.java)
                            val keep = pending.toHashSet()
                            manager?.activeNotifications?.forEach { alert ->
                                val tag = alert.tag ?: return@forEach
                                if (tag.startsWith(prefix) && tag.substring(prefix.length) !in keep) {
                                    manager.cancel(tag, alert.id)
                                }
                            }
                        }
                        result.success(true)
                    }
                    "startWatchService" -> {
                        if (TaskWatchService.timedOut) {
                            result.success(false)
                            return@setMethodCallHandler
                        }
                        val title = call.argument<String>("title") ?: ""
                        val body = call.argument<String>("body") ?: ""
                        val sessionId = call.argument<String>("sessionId")
                        try {
                            val svc = Intent(this, TaskWatchService::class.java).apply {
                                putExtra(TaskWatchService.EXTRA_TITLE, title)
                                putExtra(TaskWatchService.EXTRA_BODY, body)
                                if (!sessionId.isNullOrBlank()) {
                                    putExtra(TaskWatchService.EXTRA_SESSION_ID, sessionId)
                                }
                            }
                            ContextCompat.startForegroundService(this, svc)
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "stopWatchService" -> {
                        try {
                            stopService(Intent(this, TaskWatchService::class.java))
                            result.success(true)
                        } catch (_: Exception) {
                            result.success(false)
                        }
                    }
                    "consumePendingSessionId" -> {
                        val sid = pendingSessionId
                        pendingSessionId = null
                        result.success(sid)
                    }
                    "getNetworkTransport" -> result.success(currentNetworkTransport())
                    "readVoiceKey", "writeVoiceKey" -> {
                        audioExecutor.execute {
                            try {
                                val value = if (call.method == "readVoiceKey") voiceKeys.read() else {
                                    voiceKeys.write(call.argument<String>("value") ?: "")
                                    true
                                }
                                runOnUiThread { result.success(value) }
                            } catch (_: Exception) {
                                runOnUiThread { result.error("VOICE_KEY", "Secure storage unavailable", null) }
                            }
                        }
                    }
                    "requestAudioPermission" -> requestAudioPermission(result)
                    "startRecording" -> {
                        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) != PackageManager.PERMISSION_GRANTED) {
                            result.error("NO_PERMISSION", "Microphone permission required", null)
                        } else {
                            audioExecutor.execute {
                                try {
                                    val ok = voice.startRecording()
                                    runOnUiThread { result.success(ok) }
                                } catch (e: Exception) {
                                    runOnUiThread { result.error("REC_ERR", e.message, null) }
                                }
                            }
                        }
                    }
                    "stopRecording" -> {
                        audioExecutor.execute {
                            try {
                                val data = voice.stopRecording()
                                runOnUiThread { result.success(data) }
                            } catch (e: Exception) {
                                runOnUiThread { result.error("REC_ERR", e.message, null) }
                            }
                        }
                    }
                    "cancelRecording" -> {
                        audioExecutor.execute {
                            voice.cancelRecording()
                            runOnUiThread { result.success(true) }
                        }
                    }
                    "getRecordingLevel" -> result.success(voice.getRecordingLevel())
                    "isSpeaking" -> result.success(voice.isSpeaking())
                    "completedSpeechId" -> result.success(voice.completedSpeechId())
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
        unregisterNetworkWatcher()
        audioExecutor.shutdownNow()
        if (voiceDelegate.isInitialized()) voice.dispose()
        super.onDestroy()
    }

    private fun currentNetworkTransport(): String {
        return try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return "unknown"
            val caps = cm.getNetworkCapabilities(cm.activeNetwork) ?: return "none"
            when {
                caps.hasTransport(NetworkCapabilities.TRANSPORT_WIFI) ||
                    caps.hasTransport(NetworkCapabilities.TRANSPORT_ETHERNET) -> "wifi"
                caps.hasTransport(NetworkCapabilities.TRANSPORT_CELLULAR) -> "cellular"
                else -> "other"
            }
        } catch (_: Exception) {
            "unknown"
        }
    }

    private fun registerNetworkWatcher() {
        if (netCallback != null || Build.VERSION.SDK_INT < Build.VERSION_CODES.N) return
        try {
            val cm = getSystemService(ConnectivityManager::class.java) ?: return
            lastTransport = currentNetworkTransport()
            lastNetwork = cm.activeNetwork
            lastValidated = cm.getNetworkCapabilities(lastNetwork)
                ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
            val cb = object : ConnectivityManager.NetworkCallback() {
                override fun onAvailable(network: Network) = notifyTransportChange()
                override fun onLost(network: Network) = notifyTransportChange()
                override fun onCapabilitiesChanged(network: Network, caps: NetworkCapabilities) =
                    notifyTransportChange()
            }
            cm.registerDefaultNetworkCallback(cb)
            netCallback = cb
        } catch (_: Exception) {}
    }

    private fun notifyTransportChange() {
        val cm = getSystemService(ConnectivityManager::class.java) ?: return
        val network = cm.activeNetwork
        val validated = cm.getNetworkCapabilities(network)
            ?.hasCapability(NetworkCapabilities.NET_CAPABILITY_VALIDATED) == true
        val next = currentNetworkTransport()
        val transportChanged = next != lastTransport
        val recovered = network != lastNetwork || (validated && !lastValidated)
        lastNetwork = network
        lastValidated = validated
        lastTransport = next
        runOnUiThread {
            if (transportChanged) {
                deviceChannel?.invokeMethod("networkChanged", next)
            } else if (recovered && network != null) {
                deviceChannel?.invokeMethod("networkPathChanged", null)
            }
        }
    }

    private fun unregisterNetworkWatcher() {
        val cb = netCallback ?: return
        netCallback = null
        try {
            getSystemService(ConnectivityManager::class.java)?.unregisterNetworkCallback(cb)
        } catch (_: Exception) {}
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

    // Multiple approvals and completion messages can share the same deep link.
    private fun approvalPrefix(deviceId: String) = "approval:${android.net.Uri.encode(deviceId)}:"

    private fun showTaskNotification(
        title: String,
        body: String,
        important: Boolean = false,
        sessionId: String? = null,
        approvalTag: String? = null,
        expiresAt: Long? = null,
    ) {
        if (Build.VERSION.SDK_INT >= 33 &&
            ContextCompat.checkSelfPermission(this, Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED
        ) return
        val launch = packageManager.getLaunchIntentForPackage(packageName)?.apply {
            addFlags(Intent.FLAG_ACTIVITY_SINGLE_TOP or Intent.FLAG_ACTIVITY_CLEAR_TOP)
            if (!sessionId.isNullOrBlank()) {
                // Extras alone do not distinguish PendingIntents with equal request codes.
                action = "$packageName.OPEN_SESSION.$sessionId"
                putExtra(TaskWatchService.EXTRA_SESSION_ID, sessionId)
            }
        }
        val reqCode = if (!sessionId.isNullOrBlank()) (sessionId.hashCode() and 0x7fffffff) else 0
        val pi = if (launch != null) {
            PendingIntent.getActivity(this, reqCode, launch, PendingIntent.FLAG_UPDATE_CURRENT or PendingIntent.FLAG_IMMUTABLE)
        } else null
        val channelId = if (important) "meshdesk_important" else "meshdesk_tasks"
        val builder = NotificationCompat.Builder(this, channelId)
            .setSmallIcon(R.drawable.ic_stat_meshdesk)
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
        val manager = getSystemService(NotificationManager::class.java) ?: return
        if (approvalTag != null) {
            if (expiresAt != null) {
                val remaining = expiresAt - System.currentTimeMillis()
                if (remaining <= 0) return
                builder.setTimeoutAfter(remaining)
            }
            manager.notify(approvalTag, 0, builder.setOnlyAlertOnce(true).build())
        } else {
            manager.notify(sessionId, nextNotificationId++, builder.build())
        }
    }

    private fun saveFileToDownloads(rawName: String, mimeType: String, bytes: ByteArray): String {
        val safeName = rawName.substringAfterLast('/').substringAfterLast('\\')
            .replace(Regex("""[<>:"/\\|?*\u0000-\u001F]"""), "_")
            .trim()
            .ifEmpty { "artifact_${System.currentTimeMillis()}.bin" }
        val mime = mimeType.trim().ifEmpty { "application/octet-stream" }

        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q) {
            val values = ContentValues().apply {
                put(MediaStore.Downloads.DISPLAY_NAME, safeName)
                put(MediaStore.Downloads.MIME_TYPE, mime)
                put(MediaStore.Downloads.RELATIVE_PATH, "${Environment.DIRECTORY_DOWNLOADS}/MeshDesk")
                put(MediaStore.Downloads.IS_PENDING, 1)
            }
            val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values)
                ?: throw IllegalStateException("MediaStore 无法创建下载项")
            try {
                contentResolver.openOutputStream(uri)?.use { out ->
                    out.write(bytes)
                    out.flush()
                } ?: throw IllegalStateException("无法打开输出流")
                values.clear()
                values.put(MediaStore.Downloads.IS_PENDING, 0)
                contentResolver.update(uri, values, null, null)
                return "Download/MeshDesk/$safeName"
            } catch (e: Exception) {
                contentResolver.delete(uri, null, null)
                throw e
            }
        }

        @Suppress("DEPRECATION")
        val baseDir = Environment.getExternalStoragePublicDirectory(Environment.DIRECTORY_DOWNLOADS)
            ?: getExternalFilesDir(Environment.DIRECTORY_DOWNLOADS)
            ?: filesDir
        val dir = File(baseDir, "MeshDesk").apply { if (!exists()) mkdirs() }
        val out = File(dir, safeName)
        out.writeBytes(bytes)
        return "Download/MeshDesk/$safeName"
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
