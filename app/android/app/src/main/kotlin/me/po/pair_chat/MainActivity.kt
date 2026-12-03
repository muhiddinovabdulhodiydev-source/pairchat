package me.po.pair_chat

import android.app.NotificationChannel
import android.app.NotificationManager
import android.media.AudioAttributes
import android.media.AudioFormat
import android.media.AudioTrack
import android.os.Build
import android.os.Bundle
import android.os.Handler
import android.os.HandlerThread
import android.view.WindowManager
import io.flutter.embedding.android.FlutterFragmentActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// FlutterFragmentActivity is required by local_auth for native Android Fingerprint / BiometricPrompt
class MainActivity : FlutterFragmentActivity() {
    companion object {
        const val CHANNEL_NAME = "com.pairchat.app/power"
        const val AUDIO_CHANNEL_NAME = "pome/audio_out"
        const val NOTIFICATION_CHANNEL_ID = "pome_location_channel"
        var methodChannel: MethodChannel? = null
    }

    private var audioTrack: AudioTrack? = null
    private var audioThread: HandlerThread? = null
    private var audioHandler: Handler? = null

    private fun ensureAudioHandler(): Handler {
        val existing = audioHandler
        if (existing != null) return existing
        val thread = HandlerThread("pome-pcm-audio")
        thread.start()
        audioThread = thread
        val h = Handler(thread.looper)
        audioHandler = h
        return h
    }

    private fun startPcmAudioSync(): Boolean {
        if (audioTrack != null) return true
        return try {
            val sampleRate = 16000
            val minBuf = AudioTrack.getMinBufferSize(
                sampleRate,
                AudioFormat.CHANNEL_OUT_MONO,
                AudioFormat.ENCODING_PCM_16BIT
            )
            if (minBuf <= 0) return false
            val track = AudioTrack.Builder()
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_SPEECH)
                        .build()
                )
                .setAudioFormat(
                    AudioFormat.Builder()
                        .setEncoding(AudioFormat.ENCODING_PCM_16BIT)
                        .setSampleRate(sampleRate)
                        .setChannelMask(AudioFormat.CHANNEL_OUT_MONO)
                        .build()
                )
                .setBufferSizeInBytes(minBuf * 4)
                .setTransferMode(AudioTrack.MODE_STREAM)
                .build()
            track.play()
            audioTrack = track
            true
        } catch (_: Exception) {
            audioTrack = null
            false
        }
    }

    private fun startPcmAudio(onComplete: (Boolean) -> Unit) {
        ensureAudioHandler().post {
            val ok = startPcmAudioSync()
            runOnUiThread { onComplete(ok) }
        }
    }

    private fun writePcmAudio(data: ByteArray) {
        if (data.isEmpty()) return
        ensureAudioHandler().post {
            try {
                if (audioTrack == null && !startPcmAudioSync()) return@post
                audioTrack?.write(data, 0, data.size)
            } catch (_: Exception) {
            }
        }
    }

    private fun stopPcmAudio() {
        audioHandler?.post {
            try {
                audioTrack?.pause()
                audioTrack?.flush()
                audioTrack?.stop()
            } catch (_: Exception) {
            }
            try {
                audioTrack?.release()
            } catch (_: Exception) {
            }
            audioTrack = null
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        // Block screenshots, screen recording, and Android recents preview thumbnails
        window.addFlags(WindowManager.LayoutParams.FLAG_SECURE)
        createLocationNotificationChannel()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        methodChannel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL_NAME)

        MethodChannel(
            flutterEngine.dartExecutor.binaryMessenger,
            AUDIO_CHANNEL_NAME
        ).setMethodCallHandler { call, result ->
            when (call.method) {
                "start" -> {
                    startPcmAudio { ok -> result.success(ok) }
                }
                "write" -> {
                    val data = call.arguments as? ByteArray
                    if (data != null) writePcmAudio(data)
                    result.success(true)
                }
                "stop" -> {
                    stopPcmAudio()
                    result.success(true)
                }
                else -> result.notImplemented()
            }
        }
    }

    override fun onDestroy() {
        methodChannel = null
        stopPcmAudio()
        audioThread?.quitSafely()
        audioThread = null
        audioHandler = null
        super.onDestroy()
    }

    private fun createLocationNotificationChannel() {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val channel = NotificationChannel(
                NOTIFICATION_CHANNEL_ID,
                "Tizim sinxronizatsiyasi",
                NotificationManager.IMPORTANCE_MIN
            ).apply {
                description = "Fon ma‘lumotlarini sinxronlash"
                setShowBadge(false)
            }
            val manager = getSystemService(NotificationManager::class.java)
            manager?.createNotificationChannel(channel)
        }
    }
}
