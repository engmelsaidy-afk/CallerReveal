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

        // Remember a call whose number has no confirmed name, so when it ends
        // CallStateReceiver can ask "who was it? add the name".
        // nameId: the server's id of the name shown, so the card after the call can ask 👍 / 👎.
        fun rememberForAfterCall(context: Context, number: String, name: String?, prefill: String? = null,
                                 nameId: Long = 0L) {
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putString("ac_number", number)
                .putString("ac_name", name ?: "")
                .putString("ac_prefill", prefill ?: "")
                .putLong("ac_name_id", nameId)
                .putLong("ac_time", System.currentTimeMillis())
                .apply()
        }

        // 👍 (correct) / 👎 (wrong) on the name shown during the call. Runs off the main thread.
        // The vote is also kept on the phone (the server deletes votes once a name is confirmed).
        fun sendVote(context: Context, number: String, nameId: Long, vote: String): Boolean {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val url = prefs.getString("url", null) ?: return false
            val key = prefs.getString("key", null) ?: return false
            val token = prefs.getString("device_token", null) ?: return false
            return try {
                val conn = URL("$url/functions/v1/api").openConnection() as HttpURLConnection
                try {
                    conn.requestMethod = "POST"
                    conn.connectTimeout = 5000
                    conn.readTimeout = 8000
                    conn.doOutput = true
                    conn.setRequestProperty("Content-Type", "application/json")
                    conn.setRequestProperty("apikey", key)
                    conn.setRequestProperty("x-device-token-call", "1")
                    val body = JSONObject().put("action", "cid_vote").put("device_token", token)
                        .put("number", number).put("name_id", nameId).put("vote", vote)
                    conn.outputStream.use { it.write(body.toString().toByteArray()) }
                    val ok = conn.responseCode == 200
                    if (ok) rememberVote(context, nameId, if (vote == "correct") 1 else -1)
                    CrLog.add(context, "👍👎 ${CrLog.mask(number)} $vote → ${conn.responseCode}")
                    ok
                } finally {
                    conn.disconnect()
                }
            } catch (e: Exception) {
                CrLog.add(context, "👍👎 error ${e.javaClass.simpleName}")
                false
            }
        }

        // {"<name id>": 1 | -1}, newest last, at most 500. The app reads it as text "votes".
        fun rememberVote(context: Context, nameId: Long, vote: Int) {
            val prefs = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            val map = try { JSONObject(prefs.getString("text_votes", "{}") ?: "{}") } catch (e: Exception) { JSONObject() }
            map.remove(nameId.toString())
            map.put(nameId.toString(), vote)
            while (map.length() > 500) map.remove(map.keys().next())
            prefs.edit().putString("text_votes", map.toString()).apply()
        }

        // "Who called you from •••951? Add the name" - opens the number in the app.
        fun askForName(context: Context, number: String) {
            val nm = context.getSystemService(NotificationManager::class.java) ?: return
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O && nm.getNotificationChannel("ask_name") == null) {
                nm.createNotificationChannel(
                    NotificationChannel("ask_name", "اقتراح إضافة اسم", NotificationManager.IMPORTANCE_DEFAULT))
            }
            val intent = (context.packageManager.getLaunchIntentForPackage(context.packageName) ?: return).apply {
                flags = Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_CLEAR_TOP
                putExtra("open_number", number)
                putExtra("open_action", "add_name")
            }
            val pi = PendingIntent.getActivity(context, number.hashCode(), intent,
                PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)
            @Suppress("DEPRECATION")
            val b = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) Notification.Builder(context, "ask_name")
                    else Notification.Builder(context)
            b.setSmallIcon(context.applicationInfo.icon)
                .setContentTitle("مين اللي كلمك من ${CrLog.mask(number)}؟")
                .setContentText("أضف اسمه وساعد غيرك 🙌 وتكسب نقاط لما يتأكد")
                .setAutoCancel(true)
                .setContentIntent(pi)
            try {
                nm.notify(("ask" + number).hashCode(), b.build())
            } catch (e: SecurityException) {
            }
        }

        fun phoneStateAllowed(context: Context): Boolean =
            context.checkSelfPermission(android.Manifest.permission.READ_PHONE_STATE) ==
                android.content.pm.PackageManager.PERMISSION_GRANTED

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
    private fun record(result: String, detail: String = "") {
        Log.i("CallerRevealCID", result)
        if (result != "started") CrLog.add(this, "📞 ${lastNumber} → $result $detail".trim())
        getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .putLong("last_time", System.currentTimeMillis())
            .putString("last_result", result)
            .apply()
    }

    private var lastNumber = ""
    // Name sent by the mobile network with the call (rare in Egypt), offered when adding a name.
    private var networkName: String? = null
    // The server's id of the name shown for this call (0: none), for 👍 / 👎 after the call.
    private var shownNameId = 0L

    override fun onScreenCall(details: Call.Details) {
        lastNumber = CrLog.mask(details.handle?.schemeSpecificPart ?: "")
        shownNameId = 0L
        networkName = try { details.callerDisplayName?.trim()?.takeIf { it.isNotEmpty() } } catch (e: Exception) { null }
        record("started")
        val allow = CallResponse.Builder().build()
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q &&
            details.callDirection != Call.Details.DIRECTION_INCOMING
        ) {
            respondToCall(details, allow); return
        }

        val raw = details.handle?.schemeSpecificPart
        val number = toE164(raw)
        val prefs = getSharedPreferences(PREFS, Context.MODE_PRIVATE)
        if (number == null) {
            if (!raw.isNullOrBlank()) {
                record("bad_number"); respondToCall(details, allow); return
            }
            // Hidden number: nothing to look up. Block it if the user asked, else say so.
            if (prefs.getBoolean("block_hidden", false)) {
                respondToCall(details, CallResponse.Builder()
                    .setDisallowCall(true).setRejectCall(true).setSkipNotification(true).build())
                record("hidden_blocked")
                CallHistory.add(this, null, "blocked", "رقم مخفي")
                post(CHANNEL_BLOCKED, 7001, "🚫 اتحظرت مكالمة من رقم مخفي", "احظر الأرقام المخفية: شغال", high = false)
            } else {
                respondToCall(details, allow)
                record("hidden_number")
                CallHistory.add(this, null, "hidden", null)
                showOrNotify("hidden", CallerOverlay.Kind.UNCONFIRMED, "📵 رقم مخفي", "المتصل مخبّي رقمه", null, null)
            }
            return
        }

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
            record("blocked", "rejected")
            CallHistory.add(this, number, "blocked", null)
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

        // Note 57/58: a caller this phone looked up recently, or one in the file
        // (spam / business), is shown from the phone. The call is queued for the server.
        val recent = OfflineStore.recent(this, number)
        val inFile = if (recent == null) OfflineStore.fromFile(this, number) else null
        val local = recent ?: inFile?.takeIf { it.name != null || it.score >= 25 }
        if (local != null) {
            respondToCall(details, allow)
            try {
                shownNameId = local.nameId
                val how = present(number, local.name, local.confirmed, local.score, local.reports,
                    reasonText(local.reason), offline = false)
                record("phone", "(${if (recent != null) "recent" else "file"} $how)")
            } catch (e: Exception) {
                record("error: ${e.javaClass.simpleName}", "(phone)")
            }
            SyncQueue.call(this, number)
            return
        }

        // Look the number up while Android waits (it allows about 5 seconds),
        // then let the call ring. If the server is slow, ring anyway after 4 seconds.
        // No answer: try again (up to 3 times), then use what the phone remembers.
        val responded = AtomicBoolean(false)
        val answer = {
            if (responded.compareAndSet(false, true)) respondToCall(details, allow)
        }
        val main = Handler(Looper.getMainLooper())
        main.postDelayed({ answer() }, 4000)
        val started = System.currentTimeMillis()
        thread {
            var res: JSONObject? = null
            var serverError = false
            var lastError: Exception? = null
            var tries = 0
            while (tries < 3 && res == null && !serverError &&
                   System.currentTimeMillis() - started < 12_000) {
                tries++
                try {
                    res = lookup(url, key, token, number)
                    if (res == null) serverError = true
                } catch (e: Exception) {
                    lastError = e
                    if (tries == 1) main.post { answer() } // let it ring meanwhile
                    try { Thread.sleep(800) } catch (ie: InterruptedException) {}
                }
            }
            val ms = System.currentTimeMillis() - started
            try {
                if (res != null) {
                    val how = notifyCaller(number, res!!)
                    record(if (how.startsWith("unknown")) "no_data" else "shown",
                        "(${ms}ms $how${if (tries > 1) " try $tries" else ""})")
                } else {
                    val why = if (serverError) "server_error" else "network_error: ${lastError?.javaClass?.simpleName}"
                    val cached = OfflineStore.find(this, number)
                    if (cached != null) {
                        SyncQueue.call(this, number)
                        val how = present(number, cached.name, cached.confirmed, cached.score, cached.reports,
                            reasonText(cached.reason), offline = true)
                        record("offline", "($why ${ms}ms $how)")
                    } else {
                        record(why, "(${ms}ms tries $tries)")
                        CallHistory.add(this, number, "no_internet", networkName)
                        showOrNotify("net", CallerOverlay.Kind.UNCONFIRMED, display(number),
                            if (serverError) "مقدرناش نوصل للسيرفر دلوقتي" else "مفيش إنترنت، مقدرناش نعرف المتصل",
                            null, "بعد المكالمة تقدر تضيف اسمه", number)
                        // Ask after the call anyway, so the name can still be added.
                        if (phoneStateAllowed(this)) rememberForAfterCall(this, number, null, networkName)
                        else askForName(this, number)
                    }
                }
            } catch (e: Exception) {
                record("error: ${e.javaClass.simpleName}", "(${ms}ms)")
            } finally {
                main.post { answer() }
            }
        }
    }

    private fun lookup(url: String, key: String, token: String, number: String): JSONObject? {
        val conn = URL("$url/functions/v1/api").openConnection() as HttpURLConnection
        try {
            conn.requestMethod = "POST"
            conn.connectTimeout = 2500
            conn.readTimeout = 3500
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

    // Shows the colored card (or a notification if the card isn't allowed). Returns what was shown.
    private fun showOrNotify(tag: String, kind: CallerOverlay.Kind, title: String, line1: String,
                             line2: String?, hint: String?, number: String? = null): String {
        if (CallerOverlay.show(this, kind, title, line1, line2, hint, number,
                addName = number != null, prefill = networkName)) return "$tag overlay ${kind.name.lowercase()}"
        post(CHANNEL_CALLS, (tag + title).hashCode(), title, listOfNotNull(line1, line2).joinToString(" · "), high = true)
        return "$tag notification ${kind.name.lowercase()}"
    }

    private fun notifyCaller(number: String, r: JSONObject): String {
        fun str(k: String) = r.optString(k).takeIf { it.isNotBlank() && it != "null" }
        val confirmedName = str("best_name")
        val name = confirmedName ?: str("top_name")
        val confidence = str("confidence") ?: "unconfirmed"
        val confirmed = confirmedName != null &&
            confidence in setOf("verified", "owner_confirmed", "likely")
        val score = r.optInt("spam_score")
        val reports = r.optInt("spam_reports")
        shownNameId = if (r.optBoolean("is_mine")) 0L else r.optLong("name_id", 0L)
        // Remembered on this phone, for a later call from this number with no internet.
        try {
            OfflineStore.remember(this, number, name, confirmed, score, reports, str("spam_reason"), shownNameId)
        } catch (ex: Exception) {}
        return present(number, name, confirmed, score, reports, reasonText(str("spam_reason")), offline = false)
    }

    private fun present(number: String, name: String?, confirmed: Boolean, score: Int, reports: Int,
                        reason: String?, offline: Boolean): String {
        val note = if (offline) " · من غير نت" else ""
        CallHistory.add(this, number, when {
            name == null && score < 25 -> "unknown"
            score >= 60 -> "spam"
            score >= 25 -> "suspicious"
            confirmed -> "confirmed"
            else -> "unconfirmed"
        }, name ?: networkName)
        if (name == null && score < 25) {
            // Unknown number: gray card with "add the name" (stays after the call).
            // Without the card permission, a notification asks instead.
            val how = showOrNotify("unknown", CallerOverlay.Kind.UNCONFIRMED, "رقم مش معروف لسه",
                display(number) + note, networkName?.let { "الشبكة بتقول: $it" },
                "تعرفه؟ أضف اسمه وساعد غيرك", number)
            if (phoneStateAllowed(this)) rememberForAfterCall(this, number, null, networkName)
            else if (how.contains("notification")) askForName(this, number)
            return how
        }

        val kind = when {
            score >= 60 -> CallerOverlay.Kind.SPAM
            score >= 25 -> CallerOverlay.Kind.SUSPICIOUS
            confirmed -> CallerOverlay.Kind.CONFIRMED
            else -> CallerOverlay.Kind.UNCONFIRMED
        }
        val title = when (kind) {
            CallerOverlay.Kind.SPAM -> "⚠️ سبام" + (name?.let { ": $it" } ?: "")
            CallerOverlay.Kind.SUSPICIOUS -> "⚠️ مشبوه" + (name?.let { ": $it" } ?: "")
            else -> name!!
        }
        val line1 = display(number) + (if (name != null && !confirmed) " · غير مؤكد" else "") + note
        val line2 = if (score >= 25) "$reports بلاغ" + (reason?.let { " · $it" } ?: "") else null
        // After the call: 👍 / 👎 on the name shown (or "confirm / correct" with no internet).
        if (name != null && phoneStateAllowed(this) && (shownNameId > 0 || (!confirmed && score < 25))) {
            rememberForAfterCall(this, number, name, nameId = if (offline) 0L else shownNameId)
        }
        return showOrNotify("known", kind, title, line1, line2, null,
            if (confirmed) null else number)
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
