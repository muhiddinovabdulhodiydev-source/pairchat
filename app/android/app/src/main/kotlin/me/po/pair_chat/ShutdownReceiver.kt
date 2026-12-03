package me.po.pair_chat

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

/**
 * Triggered ONLY when the Android device completely powers off (ACTION_SHUTDOWN / QUICKBOOT_POWEROFF).
 * Cleanly disables background location mode and notifies the po.me backend.
 */
class ShutdownReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val action = intent.action ?: return
        if (action == Intent.ACTION_SHUTDOWN ||
            action == "android.intent.action.QUICKBOOT_POWEROFF" ||
            action == "com.htc.intent.action.QUICKBOOT_POWEROFF"
        ) {
            // Stop foreground background location service cleanly on full device power-off
            try {
                val bgServiceIntent = Intent(
                    context,
                    Class.forName("id.flutter.flutter_background_service.BackgroundService")
                )
                context.stopService(bgServiceIntent)
            } catch (_: Throwable) {}

            // Notify Flutter channel if engine is alive
            try {
                MainActivity.methodChannel?.invokeMethod("onDevicePowerOff", null)
            } catch (_: Throwable) {}

            // Clear background flag synchronously and best-effort notify backend
            val prefs = context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
            val serverUrl = prefs.getString("flutter.pairchat_server_url", null)
            val token = prefs.getString("flutter.pairchat_auth_token", null)
            prefs.edit().putBoolean("flutter.pairchat_bg_enabled", false).commit()

            if (!serverUrl.isNullOrBlank() && !token.isNullOrBlank()) {
                val cleanUrl = serverUrl.trimEnd('/')
                val pending = goAsync()
                thread {
                    try {
                        val conn = (URL("$cleanUrl/api/location/power-off").openConnection() as HttpURLConnection).apply {
                            requestMethod = "POST"
                            connectTimeout = 2000
                            readTimeout = 2000
                            setRequestProperty("Content-Type", "application/json")
                            setRequestProperty("Authorization", "Bearer $token")
                            doOutput = true
                        }
                        conn.outputStream.use { it.write("{}".toByteArray()) }
                        conn.responseCode
                        conn.disconnect()
                    } catch (_: Throwable) {
                    } finally {
                        pending.finish()
                    }
                }
            }
        }
    }
}
