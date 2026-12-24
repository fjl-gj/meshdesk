package com.meshdesk.app

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioDeviceCallback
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
import android.speech.tts.UtteranceProgressListener
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.Locale
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.math.sqrt

class VoiceController(private val context: Context, private val headsetLost: () -> Unit) {
    private val audio = context.getSystemService(AudioManager::class.java)
    private fun isHeadset(d: AudioDeviceInfo): Boolean =
        d.isSink && (d.type == AudioDeviceInfo.TYPE_BLUETOOTH_A2DP ||
            d.type == AudioDeviceInfo.TYPE_BLUETOOTH_SCO ||
            d.type == AudioDeviceInfo.TYPE_WIRED_HEADSET ||
            d.type == AudioDeviceInfo.TYPE_WIRED_HEADPHONES ||
            d.type == AudioDeviceInfo.TYPE_USB_HEADSET ||
            (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S && d.type == AudioDeviceInfo.TYPE_BLE_HEADSET))
    private val outputs = object : AudioDeviceCallback() {
        override fun onAudioDevicesRemoved(removed: Array<out AudioDeviceInfo>) {
            if (removed.any(::isHeadset)) {
                stopSpeaking()
                headsetLost()
            }
        }
    }
    init {
        audio?.registerAudioDeviceCallback(outputs, Handler(Looper.getMainLooper()))
    }
    private val sampleRate = 16000
    private val maxRecordBytes = sampleRate * 2 * 120 // 120s safety cap
    private val recording = AtomicBoolean(false)
    @Volatile private var activeRecorder: AudioRecord? = null
    private var recordThread: Thread? = null
    @Volatile private var readFailed = false
    private var pcmBuffer = ByteArrayOutputStream()
    @Volatile private var currentLevel: Float = 0f
    @Volatile private var peakLevel: Float = 0f

    private val mainHandler = Handler(Looper.getMainLooper())
    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var ttsInitializing = false
    // TTS callbacks may arrive after stop() or QUEUE_FLUSH. Only the current
    // utterance can signal normal completion and permit a new microphone turn.
    private var engineGeneration = 0
    private var speechSequence = 0L
    private var activeSpeech: String? = null
    private var completedSpeech: String? = null
    private var pendingSpeak: PendingSpeak? = null

    private data class PendingSpeak(
        val text: String,
        val lang: String,
        val rate: Float,
        val cb: (Map<String, Any>) -> Unit,
    )

    @SuppressLint("MissingPermission")
    fun startRecording(): Boolean {
        if (recording.get() || recordThread != null) return false
        pruneStaleVoiceCache()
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
        val buffer = ByteArrayOutputStream(64 * 1024)
        pcmBuffer = buffer
        readFailed = false
        currentLevel = 0f
        peakLevel = 0f
        activeRecorder = recorder
        recording.set(true)
        try {
            recorder.startRecording()
            check(recorder.recordingState == AudioRecord.RECORDSTATE_RECORDING)
        } catch (e: Exception) {
            activeRecorder = null
            recording.set(false)
            recorder.release()
            throw e
        }
        recordThread = Thread {
            val chunk = ByteArray(2048)
            var totalBytes = 0
            try {
                while (recording.get() && activeRecorder === recorder) {
                    val n = recorder.read(chunk, 0, chunk.size)
                    if (activeRecorder !== recorder) break
                    if (n > 0) {
                        val lvl = computeRmsLevel(chunk, n)
                        currentLevel = lvl
                        if (lvl > peakLevel) peakLevel = lvl
                        val count = minOf(n, maxRecordBytes - totalBytes)
                        synchronized(buffer) { buffer.write(chunk, 0, count) }
                        totalBytes += count
                        if (totalBytes >= maxRecordBytes) {
                            recording.set(false)
                            break
                        }
                    } else if (n < 0) {
                        if (recording.get()) readFailed = true
                        break
                    }
                }
            } catch (_: Exception) {
                if (activeRecorder === recorder && recording.get()) readFailed = true
            } finally {
                if (activeRecorder === recorder) {
                    recording.set(false)
                    currentLevel = 0f
                    activeRecorder = null
                }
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

    private fun pruneStaleVoiceCache() {
        try {
            val cutoff = System.currentTimeMillis() - 10 * 60 * 1000L
            context.cacheDir.listFiles { f ->
                f.isFile && f.name.startsWith("meshdesk_voice_") && f.name.endsWith(".wav")
            }?.forEach { f ->
                if (f.lastModified() < cutoff) f.delete()
            }
        } catch (_: Exception) {}
    }

    private fun computeRmsLevel(buf: ByteArray, len: Int): Float {
        val samples = len / 2
        if (samples <= 0) return 0f
        var sumSq = 0.0
        var i = 0
        while (i + 1 < len) {
            val lo = buf[i].toInt() and 0xFF
            val hi = buf[i + 1].toInt() shl 8
            val sample = (hi or lo).toShort().toDouble() / 32768.0
            sumSq += sample * sample
            i += 2
        }
        val rms = sqrt(sumSq / samples)
        // Boost normal voice RMS (~0.02..0.25) into a vivid 0..1 UI meter range.
        return (rms * 4.5).coerceIn(0.0, 1.0).toFloat()
    }

    fun getRecordingLevel(): Double = if (recording.get()) currentLevel.toDouble() else 0.0

    fun isSpeaking(): Boolean = activeSpeech != null || (tts?.isSpeaking == true)
    fun completedSpeechId(): String? = completedSpeech

    fun stopRecording(): Map<String, Any>? {
        val wasRec = recording.compareAndSet(true, false)
        if (!wasRec && recordThread == null) return null
        try {
            activeRecorder?.stop()
        } catch (_: Exception) {}
        try {
            recordThread?.join(1500)
        } catch (_: Exception) {}
        val incomplete = readFailed || recordThread?.isAlive == true
        activeRecorder = null
        recordThread = null
        val pcm = synchronized(pcmBuffer) { pcmBuffer.toByteArray() }
        pcmBuffer = ByteArrayOutputStream()
        val peak = peakLevel.toDouble()
        currentLevel = 0f
        peakLevel = 0f
        if (incomplete) throw IllegalStateException("Microphone interrupted")
        if (pcm.size < 10240) return null
        val durationMs = pcm.size.toLong() * 1000 / (sampleRate * 2)
        val outFile = File(context.cacheDir, "meshdesk_voice_${System.currentTimeMillis()}.wav")
        try {
            writeWavFile(outFile, pcm, sampleRate)
        } catch (e: Exception) {
            outFile.delete()
            throw e
        }
        return mapOf(
            "path" to outFile.absolutePath,
            "durationMs" to durationMs.toInt(),
            "size" to outFile.length().toInt(),
            "peakLevel" to peak,
        )
    }

    fun cancelRecording() {
        val wasRec = recording.compareAndSet(true, false)
        if (wasRec || recordThread != null) {
            try {
                activeRecorder?.stop()
            } catch (_: Exception) {}
            try {
                recordThread?.join(800)
            } catch (_: Exception) {}
            activeRecorder = null
            recordThread = null
            pcmBuffer = ByteArrayOutputStream()
            currentLevel = 0f
            peakLevel = 0f
        }
    }

    fun speakText(text: String, lang: String, rate: Float = 1.0f, onResult: (Map<String, Any>) -> Unit) {
        val clean = text.trim()
        if (clean.isEmpty()) {
            onResult(mapOf("ok" to false, "error" to "播报内容为空"))
            return
        }
        val clampedRate = rate.coerceIn(0.6f, 2.0f)
        val replied = AtomicBoolean(false)
        fun finish(res: Map<String, Any>) {
            if (replied.compareAndSet(false, true)) {
                mainHandler.post { onResult(res) }
            }
        }
        if (tts != null && ttsReady) {
            finish(doSpeak(clean, lang, clampedRate))
            return
        }
        pendingSpeak?.cb?.invoke(mapOf("ok" to false, "error" to "已被新的播报请求替换"))
        pendingSpeak = PendingSpeak(clean, lang, clampedRate, ::finish)
        if (ttsInitializing) return
        try {
            tts?.shutdown()
        } catch (_: Exception) {}
        tts = null
        ttsReady = false
        ttsInitializing = true
        val generation = ++engineGeneration
        mainHandler.postDelayed({
            if (generation == engineGeneration && ttsInitializing && !ttsReady) {
                engineGeneration++
                try { tts?.shutdown() } catch (_: Exception) {}
                tts = null
                ttsInitializing = false
                val p = pendingSpeak
                pendingSpeak = null
                p?.cb?.invoke(
                    mapOf(
                        "ok" to false,
                        "error" to "系统播报响应超时，请检查系统文字转语音设置",
                    ),
                )
            }
        }, 4500L)

        tts = TextToSpeech(context.applicationContext) { status ->
            if (generation != engineGeneration) return@TextToSpeech
            ttsInitializing = false
            ttsReady = status == TextToSpeech.SUCCESS
            val pending = pendingSpeak
            pendingSpeak = null
            if (!ttsReady) {
                try {
                    tts?.shutdown()
                } catch (_: Exception) {}
                tts = null
                pending?.cb?.invoke(
                    mapOf(
                        "ok" to false,
                        "error" to "系统 TTS 引擎初始化失败 (code=$status)，请检查系统「文字转语音(TTS)」是否已安装引擎",
                    ),
                )
                return@TextToSpeech
            }
            tts?.setOnUtteranceProgressListener(object : UtteranceProgressListener() {
                private fun finishSpeech(id: String?, success: Boolean) {
                    mainHandler.post {
                        if (id != null && id == activeSpeech) {
                            activeSpeech = null
                            completedSpeech = if (success) id else null
                        }
                    }
                }
                override fun onStart(utteranceId: String?) {}
                override fun onDone(utteranceId: String?) = finishSpeech(utteranceId, true)
                override fun onStop(utteranceId: String?, interrupted: Boolean) = finishSpeech(utteranceId, false)
                @Deprecated("Deprecated in Java")
                override fun onError(utteranceId: String?) = finishSpeech(utteranceId, false)
                override fun onError(utteranceId: String?, errorCode: Int) = finishSpeech(utteranceId, false)
            })
            if (pending != null) {
                pending.cb(doSpeak(pending.text, pending.lang, pending.rate))
            }
        }
    }

    private fun doSpeak(text: String, lang: String, rate: Float): Map<String, Any> {
        val engine = tts ?: return mapOf("ok" to false, "error" to "TTS 引擎未就绪")
        val attrs = AudioAttributes.Builder()
            .setUsage(AudioAttributes.USAGE_MEDIA)
            .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
            .build()
        engine.setAudioAttributes(attrs)
        engine.setSpeechRate(rate)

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
        val id = "md_" + (++speechSequence)
        activeSpeech = id
        completedSpeech = null
        val ret = engine.speak(text, TextToSpeech.QUEUE_FLUSH, params, id)
        if (ret != TextToSpeech.SUCCESS) activeSpeech = null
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
            "speechId" to id,
            "engine" to engineName,
            "warning" to warn,
        )
    }

    fun stopSpeaking() {
        pendingSpeak?.cb?.invoke(mapOf("ok" to false, "error" to "Stopped"))
        pendingSpeak = null
        activeSpeech = null
        completedSpeech = null
        try {
            tts?.stop()
        } catch (_: Exception) {}
    }

    fun isHeadsetAudioConnected(): Boolean =
        audio?.getDevices(AudioManager.GET_DEVICES_OUTPUTS)?.any(::isHeadset) == true

    fun dispose() {
        engineGeneration++
        audio?.unregisterAudioDeviceCallback(outputs)
        stopSpeaking()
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
