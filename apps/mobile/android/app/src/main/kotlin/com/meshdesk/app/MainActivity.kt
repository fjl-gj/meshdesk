package com.meshdesk.app

import android.annotation.SuppressLint
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.net.NetworkInterface

class MainActivity : FlutterActivity() {
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.meshdesk.app/device_info")
            .setMethodCallHandler { call, result ->
                if (call.method == "getDeviceInfo") {
                    result.success(collectDeviceInfo())
                } else {
                    result.notImplemented()
                }
            }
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
