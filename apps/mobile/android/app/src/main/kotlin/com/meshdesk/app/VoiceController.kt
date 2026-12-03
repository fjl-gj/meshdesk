package com.meshdesk.app

import android.annotation.SuppressLint
import android.content.Context
import android.media.AudioDeviceInfo
import android.media.AudioFormat
import android.media.AudioManager
import android.media.AudioRecord
import android.media.MediaRecorder
import android.os.Build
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

    private var tts: TextToSpeech? = null
    private var ttsReady = false
    private var pendingSpeak: Pair<String, String>? = null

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

    fun speakText(text: String, lang: String) {
        val clean = text.trim()
        if (clean.isEmpty()) return
        if (tts == null) {
            pendingSpeak = clean to lang
            tts = TextToSpeech(context.applicationContext) { status ->
                ttsReady = status == TextToSpeech.SUCCESS
                val pending = pendingSpeak
                pendingSpeak = null
                if (ttsReady && pending != null) {
                    doSpeak(pending.first, pending.second)
                }
            }
            return
        }
        if (!ttsReady) {
            pendingSpeak = clean to lang
            return
        }
        doSpeak(clean, lang)
    }

    private fun doSpeak(text: String, lang: String) {
        val engine = tts ?: return
        val locale = if (lang.startsWith("en", ignoreCase = true)) Locale.US else Locale.SIMPLIFIED_CHINESE
        engine.language = locale
        engine.speak(text, TextToSpeech.QUEUE_FLUSH, null, "md_${System.currentTimeMillis()}")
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
