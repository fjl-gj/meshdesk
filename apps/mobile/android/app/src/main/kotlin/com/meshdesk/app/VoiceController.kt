package com.meshdesk.app

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.Looper
import android.speech.tts.TextToSpeech
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean

class VoiceController(private val context: Context) {
    private val sampleRate = 16000
    private val recording = AtomicBoolean(false)
    private var recordThread: Thread? = null
    private var pcmBuffer = ByteArrayOutputStream()
    private var startedAtMs: Long = 0L

    private val mainHandler = Handler(Looper.getMainLooper())
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsInitializing = false
    private var pendingSpeak: Triple<String, String, (Map<String, Any>) -> Unit>? = null

    @SuppressLint("MissingPermission")
    fun startRecording(): Boolean {
        if (recording.get()) return true
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) throw IllegalStateException("AudioRecord unavailable")
        val bufSize = maxOf(minBuf * 2, 4096)
        val recorder = AudioRecord(
            MediaRecorder.AudioSource.VOICE_RECOGNITION,
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
            bufSize,
        )
        if (recorder.state != AudioRecord.STATE_INITIALIZED) {
            recorder.release()
            throw IllegalStateException("Microphone initialization failed")
        }
        pcmBuffer = ByteArrayOutputStream(64 * 1024)
        startedAtMs = System.currentTimeMillis()
        recording.set(true)
        recorder.startRecording()
        recordThread = Thread {
            val chunk = ByteArray(2048)
            try {
                while (recording.get()) {
                    val n = recorder.read(chunk, 0, chunk.size)
                    if (n > 0) {
                        synchronized(pcmBuffer) { pcmBuffer.write(chunk, 0, n) }
                    }
                }
            } finally {
                try {
                    recorder.stop()
                } catch (_: Exception) {}
                recorder.release()
            }
        }.apply {
            name = "meshdesk-audio-rec"
            start()
        }
        return true
    }

    fun stopRecording(): Map<String, Any>? {
        if (!recording.compareAndSet(true, false)) return null
        try {
            recordThread?.join(1500)
        } catch (_: Exception) {}
        recordThread = null
        val durationMs = (System.currentTimeMillis() - startedAtMs).coerceAtLeast(0L)
        val pcm = synchronized(pcmBuffer) { pcmBuffer.toByteArray() }
        pcmBuffer = ByteArrayOutputStream()
        if (pcm.size < 3200) return null
        val outFile = File(context.cacheDir, "meshdesk_voice_${System.currentTimeMillis()}.wav")
        writeWavFile(outFile, pcm, sampleRate)
        return mapOf(
            "path" to outFile.absolutePath,
            "durationMs" to durationMs.toInt(),
            "size" to outFile.length().toInt(),
        )
    }

    fun cancelRecording() {
        if (recording.compareAndSet(true, false)) {
            try {
                recordThread?.join(800)
            } catch (_: Exception) {}
            recordThread = null
            pcmBuffer = ByteArrayOutputStream()
        }
    }

    fun speakText(text: String, lang: String, onResult: (Map<String, Any>) -> Unit) {
        val clean = text.trim()
        if (clean.isEmpty()) {
            onResult(mapOf("ok" to false, "error" to "播报内容为空"))
            return
        }
        val replied = AtomicBoolean(false)
        fun finish(res: Map<String, Any>) {
            if (replied.compareAndSet(false, true)) {
                mainHandler.post { onResult(res) }
            }
        }
        if (tts != null && ttsReady) {
            finish(doSpeak(clean, lang))
            return
        }
        pendingSpeak?.third?.invoke(mapOf("ok" to false, "error" to "已被新的播报请求替换"))
        pendingSpeak = Triple(clean, lang, ::finish)
        if (ttsInitializing) return
        try {
            tts?.shutdown()
        } catch (_: Exception) {}
        tts = null
        ttsReady = false
        ttsInitializing = true
        mainHandler.postDelayed({
            if (ttsInitializing && !ttsReady) {
                ttsInitializing = false
                val p = pendingSpeak
                pendingSpeak = null
                p?.third?.invoke(
                    mapOf(
                        "ok" to false,
                        "error" to "系统语音引擎响应超时，请到系统「文字转语音」设置中启用或下载中文语音包",
                    ),
                )
            }
        }, 4500L)

        tts = TextToSpeech(context.applicationContext) { status ->
            ttsInitializing = false
            ttsReady = status == TextToSpeech.SUCCESS
            val pending = pendingSpeak
            pendingSpeak = null
            if (!ttsReady) {
                try {
                    tts?.shutdown()
                } catch (_: Exception) {}
                tts = null
                pending?.third?.invoke(
                    mapOf(
                        "ok" to false,
                        "error" to "系统 TTS 引擎初始化失败 (code=$status)，请检查系统「文字转语音(TTS)」是否已安装引擎",
                    ),
                )
                return@TextToSpeech
            }
            if (pending != null) {
                pending.third(doSpeak(pending.first, pending.second))
            }
        }
    }

    private fun doSpeak(text: String, lang: String): Map<String, Any> {
        val engine = tts ?: return mapOf("ok" to false, "error" to "TTS 引擎未就绪")
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        engine.setAudioAttributes(attrs)

        val candidates = if (lang.startsWith("en", ignoreCase = true)) {
            listOf(Locale.US, Locale.ENGLISH, Locale.getDefault())
        } else {
            listOf(Locale.SIMPLIFIED_CHINESE, Locale.CHINA, Locale.CHINESE, Locale.getDefault())
        }
        var langOk = false
        for (loc in candidates) {
            val r = engine.setLanguage(loc)
            if (r != TextToSpeech.LANG_MISSING_DATA && r != TextToSpeech.LANG_NOT_SUPPORTED) {
                langOk = true
                break
            }
        }
        val params = Bundle().apply {
            putString(TextToSpeech.Engine.KEY_PARAM_STREAM, AudioManager.STREAM_MUSIC.toString())
            putFloat(TextToSpeech.Engine.KEY_PARAM_VOLUME, 1.0f)
        }
        val ret = engine.speak(text, TextToSpeech.QUEUE_FLUSH, params, "md_${System.currentTimeMillis()}")
        val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager
        val muted = (am?.getStreamVolume(AudioManager.STREAM_MUSIC) ?: 1) <= 0
        val engineName = engine.defaultEngine ?: ""
        if (ret != TextToSpeech.SUCCESS) {
            return mapOf(
                "ok" to false,
                "engine" to engineName,
                "error" to "语音播报调用失败 (ret=$ret)，请检查系统文字转语音引擎设置",
            )
        }
        val warn = when {
            muted -> "当前手机媒体音量为 0，请调大音量"
            !langOk -> "未检测到对应语言包，已使用默认语音引擎尝试播报"
            else -> ""
        }
        return mapOf(
            "ok" to true,
            "muted" to muted,
            "engine" to engineName,
            "warning" to warn,
        )
    }

    fun stopSpeaking() {
        pendingSpeak = null
        try {
            tts?.stop()
        } catch (_: Exception) {}
    }

    fun isHeadsetAudioConnected(): Boolean {
        val am = context.getSystemService(Context.AUDIO_SERVICE) as? AudioManager ?: return false
        val devices = am.getDevices(AudioManager.GET_DEVICES_OUTPUTS)
        for (d in devices) {
            when (d.type) {
                AudioDeviceInfo.TYPE_BLUETOOTH_A2DP,
                AudioDeviceInfo.TYPE_BLUETOOTH_SCO,
                AudioDeviceInfo.TYPE_WIRED_HEADSET,
                AudioDeviceInfo.TYPE_WIRED_HEADPHONES,
                AudioDeviceInfo.TYPE_USB_HEADSET -> return true
                else -> {
                    if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S &&
                        (d.type == AudioDeviceInfo.TYPE_BLE_HEADSET ||
                            d.type == AudioDeviceInfo.TYPE_BLE_SPEAKER)
                    ) {
                        return true
                    }
                }
            }
        }
        return false
    }

    fun dispose() {
        cancelRecording()
        try {
            tts?.stop()
            tts?.shutdown()
        } catch (_: Exception) {}
        tts = null
        ttsReady = false
        ttsInitializing = false
    }

    private fun writeWavFile(file: File, pcm: ByteArray, rate: Int) {
        val header = ByteBuffer.allocate(44).order(ByteOrder.LITTLE_ENDIAN).apply {
            put("RIFF".toByteArray(Charsets.US_ASCII))
            putInt(36 + pcm.size)
            put("WAVE".toByteArray(Charsets.US_ASCII))
            put("fmt ".toByteArray(Charsets.US_ASCII))
            putInt(16)
            putShort(1)
            putShort(1)
            putInt(rate)
            putInt(rate * 2)
            putShort(2)
            putShort(16)
            put("data".toByteArray(Charsets.US_ASCII))
            putInt(pcm.size)
        }.array()
        FileOutputStream(file).use { out ->
            out.write(header)
            out.write(pcm)
        }
    }
}
