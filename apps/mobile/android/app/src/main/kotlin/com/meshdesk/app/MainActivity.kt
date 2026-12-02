package com.meshdesk.app

import android.annotation.SuppressLint
import android.content.Intent
import android.os.Build
import android.provider.Settings
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.net.NetworkInterface

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.meshdesk.app/device_info")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "getDeviceInfo" -> result.success(collectDeviceInfo())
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
                    else -> result.notImplemented()
                }
            }
    }

    private fun installApkFile(path: String) {
        val file = File(path)
        if (!file.exists()) throw IllegalStateException("APK 文件不存在")
        val uri = FileProvider.getUriForFile(this, "${applicationContext.packageName}.fileprovider", file)
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, "application/vnd.android.package-archive")
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        startActivity(intent)
    }

    @SuppressLint("HardwareIds")
    private fun collectDeviceInfo(): Map<String, String> {
        val androidId = try {
            Settings.Secure.getString(contentResolver, Settings.Secure.ANDROID_ID) ?: ""
        } catch (_: Exception) {
            ""
        }
        return mapOf(
            "brand" to (Build.BRAND ?: ""),
            "manufacturer" to (Build.MANUFACTURER ?: ""),
            "model" to (Build.MODEL ?: ""),
            "device" to (Build.DEVICE ?: ""),
            "product" to (Build.PRODUCT ?: ""),
            "androidVer" to "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT})",
            "androidId" to androidId,
            "mac" to detectMacAddress(),
        )
    }

    private fun detectMacAddress(): String {
        return try {
            val ifaces = NetworkInterface.getNetworkInterfaces()?.toList() ?: return ""
            for (ni in ifaces) {
                if (ni.isLoopback || !ni.isUp) continue
                val hw = ni.hardwareAddress ?: continue
                if (hw.size != 6) continue
                val hex = hw.joinToString(":") { "%02X".format(it) }
                if (hex != "02:00:00:00:00:00" && hex != "00:00:00:00:00:00") {
                    return hex
                }
            }
            ""
        } catch (_: Exception) {
            ""
        }
    }
}
