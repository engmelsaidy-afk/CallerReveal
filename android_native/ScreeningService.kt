package com.callerid.callerid

import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.os.Build
import android.telecom.Call
import android.telecom.CallScreeningService
import android.app.Notification
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread
import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.atomic.AtomicBoolean

// Android calls this for every incoming call from a number that isn't in the contacts.
// Blocked numbers (my list, cached on the phone) are rejected at once.
// For the others, the call rings normally and a notification shows the name and spam warning.
class ScreeningService : CallScreeningService() {

    companion object {
        const val PREFS = "callerreveal_native"
        private const val CHANNEL_CALLS = "calls"
        private const val CHANNEL_BLOCKED = "blocked"

        // Same rules as the app: Egypt is the default country.
        fun toE164(raw: String?): String? {
            if (raw == null) return null
            val trimmed = raw.trim()
            var digits = trimmed.filter { it.isDigit() }
            if (digits.isEmpty()) return null
            when {
                trimmed.startsWith("+") -> {}
                digits.startsWith("00") -> digits = digits.substring(2)
                digits.startsWith("0") -> digits = "20" + digits.substring(1)
                digits.startsWith("20") && digits.length >= 11 -> {}
                digits.startsWith("1") && digits.length == 10 -> digits = "20$digits"
                else -> return null
            }
            if (digits.length < 8 || digits.length > 15) return null
            if (digits.startsWith("201") && digits.length != 12) return null
            return "+$digits"
        }

        // 0122 252 8951
        fun display(e164: String): String {
            if (e164.startsWith("+20") && e164.length == 13) {
                val local = "0" + e164.substring(3)
                return "${local.substring(0, 4)} ${local.substring(4, 7)} ${local.substring(7)}"
            }
            return e164
        }
    }

    // Last call checked, so the app can show "last call: 3:40 PM - result".
    private fun record(result: String) {
        Log.i("CallerRevealCID", result)
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putLong("last_time", System.currentTimeMillis())
            .putString("last_result", result)
            .apply()
    }

    override fun onScreenCall(details: Call.Details) {
        record("started")
        val allow = CallResponse.Builder().build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            details.callDirection != Call.Details.DIRECTION_INCOMING
        ) {
            respondToCall(details, allow); return
        }

        val raw = details.handle?.schemeSpecificPart
        val number = toE164(raw)
        if (number == null) {
            record(if (raw.isNullOrBlank()) "hidden_number" else "bad_number")
            respondToCall(details, allow); return
        }

        val prefs = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        val blocked = prefs.getStringSet("blocked", emptySet()) ?: emptySet()
        if (number in blocked) {
            respondToCall(
                details,
                CallResponse.Builder()
                    .setDisallowCall(true)
                    .setRejectCall(true)
                    .setSkipNotification(true)
                    .build()
            )
            record("blocked")
            notifyBlocked(number)
            return
        }

        val url = prefs.getString("url", null)
        val key = prefs.getString("key", null)
        val token = prefs.getString("device_token", null)
        if (url == null || key == null || token == null) {
            record("not_configured")
            respondToCall(details, allow); return
        }

        // Look the number up while Android waits (it allows about 5 seconds),
        // then let the call ring. If the server is slow, ring anyway after 4 seconds.
        val responded = AtomicBoolean(false)
        val answer = {
            if (responded.compareAndSet(false, true)) respondToCall(details, allow)
        }
        Handler(Looper.getMainLooper()).postDelayed({ answer() }, 4000)
        thread {
            try {
                val res = lookup(url, key, token, number)
                if (res == null) {
                    record("server_error")
                } else {
                    record(if (notifyCaller(number, res)) "shown" else "no_data")
                }
            } catch (e: Exception) {
                record("network_error: ${e.javaClass.simpleName}")
            } finally {
                Handler(Looper.getMainLooper()).post { answer() }
            }
        }
    }

    private fun lookup(url: String, key: String, token: String, number: String): JSONObject? {
        val conn = URL("$url/functions/v1/api").openConnection() as HttpURLConnection
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 4000
            conn.readTimeout = 4000
            conn.doOutput = true
            conn.setRequestProperty("Content-Type", "application/json")
            conn.setRequestProperty("apikey", key)
            conn.setRequestProperty("x-device-token-call", "1")
            val body = JSONObject()
                .put("action", "cid_lookup")
                .put("device_token", token)
                .put("number", number)
            conn.outputStream.use { it.write(body.toString().toByteArray()) }
            if (conn.responseCode != 200) {
                Log.w("CallerRevealCID", "server ${conn.responseCode}")
                return null
            }
            val text = conn.inputStream.bufferedReader().use { it.readText() }
            return JSONObject(text)
        } finally {
            conn.disconnect()
        }
    }

    private fun reasonText(reason: String?): String? = when (reason) {
        "sales" -> "مبيعات وتسويق"
        "fraud" -> "احتيال"
        "harassment" -> "إزعاج"
        "robocall" -> "مكالمة آلية"
        "other" -> "سبب تاني"
        else -> null
    }

    private fun notifyCaller(number: String, r: JSONObject): Boolean {
        if (r.optBoolean("removed")) return false
        val name = r.optString("best_name").takeIf { it.isNotBlank() && it != "null" }
        val score = r.optInt("spam_score")
        val reports = r.optInt("spam_reports")
        val reason = reasonText(r.optString("spam_reason"))
        if (name == null && score < 25) return false // nothing useful to show

        val title = when {
            score >= 60 -> "⚠️ سبام: ${name ?: display(number)}"
            score >= 25 -> "⚠️ مشبوه: ${name ?: display(number)}"
            else -> "📞 $name"
        }
        val lines = mutableListOf(display(number))
        if (score >= 25) lines += "$reports بلاغ" + (reason?.let { " · $it" } ?: "")
        post(CHANNEL_CALLS, number.hashCode(), title, lines.joinToString(" · "), high = true)
        return true
    }

    private fun notifyBlocked(number: String) {
        post(CHANNEL_BLOCKED, number.hashCode(), "🚫 اتحظرت مكالمة", display(number), high = false)
    }

    private fun post(channel: String, id: Int, title: String, text: String, high: Boolean) {
        val nm = getSystemService(NotificationManager::class.java) ?: return
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel(channel) == null) {
            val ch = if (channel == CHANNEL_CALLS)
                NotificationChannel(CHANNEL_CALLS, "اسم المتصل", NotificationManager.IMPORTANCE_HIGH)
            else
                NotificationChannel(CHANNEL_BLOCKED, "المكالمات المحظورة", NotificationManager.IMPORTANCE_LOW)
            nm.createNotificationChannel(ch)
        }
        val open = packageManager.getLaunchIntentForPackage(packageName)?.let {
            it.flags = Intent.FLAG_ACTIVITY_NEW_TASK
            PendingIntent.getActivity(this, 0, it, PendingIntent.FLAG_IMMUTABLE)
        }
        @Suppress("DEPRECATION")
        val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O)
            Notification.Builder(this, channel)
        else
            Notification.Builder(this).setPriority(
                if (high) Notification.PRIORITY_HIGH else Notification.PRIORITY_LOW
            )
        b.setSmallIcon(applicationInfo.icon)
            .setContentTitle(title)
            .setContentText(text)
            .setCategory(Notification.CATEGORY_CALL)
            .setAutoCancel(true)
            .setContentIntent(open)
        if (high && Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) b.setTimeoutAfter(90_000L)
        try {
            nm.notify(id, b.build())
        } catch (e: SecurityException) {
            // Notifications not allowed.
        }
    }
}
