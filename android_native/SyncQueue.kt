package com.callerid.callerid

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL
import kotlin.concurrent.thread

// What happened on this phone that the server should know, sent in one request
// every batch_send_hours (a setting from the server) or when the app opens (note 57):
//   calls shown from the phone without asking the server (for "calls a day" and vote weight)
//   👍 / 👎 from the card after a call
object SyncQueue {
    private const val KEY = "sync_queue"
    private const val MAX = 300
    @Volatile private var sending = false

    private fun prefs(ctx: Context) = ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)

    private fun nowIso(): String {
        val f = java.text.SimpleDateFormat("yyyy-MM-dd'T'HH:mm:ss'Z'", java.util.Locale.US)
        f.timeZone = java.util.TimeZone.getTimeZone("UTC")
        return f.format(java.util.Date())
    }

    @Synchronized
    private fun add(ctx: Context, e: JSONObject) {
        val p = prefs(ctx)
        val arr = try { JSONArray(p.getString(KEY, "[]")) } catch (ex: Exception) { JSONArray() }
        arr.put(e.put("at", nowIso()))
        while (arr.length() > MAX) arr.remove(0)
        p.edit().putString(KEY, arr.toString()).apply()
    }

    fun call(ctx: Context, number: String) = add(ctx, JSONObject().put("kind", "call").put("number", number))

    fun vote(ctx: Context, number: String, nameId: Long, vote: String) {
        add(ctx, JSONObject().put("kind", "vote").put("number", number).put("name_id", nameId).put("vote", vote))
        ScreeningService.rememberVote(ctx, nameId, if (vote == "correct") 1 else -1)
        ScreeningService.toE164(number)?.let { OfflineStore.forget(ctx, it) }
    }

    fun size(ctx: Context): Int = try { JSONArray(prefs(ctx).getString(KEY, "[]")).length() } catch (e: Exception) { 0 }

    // Sends the queue if batch_send_hours have passed since the last send (or now, if forced).
    fun flushIfDue(ctx: Context, force: Boolean = false) {
        val app = ctx.applicationContext
        val p = prefs(app)
        val hours = p.getString("text_cfg_batch_send_hours", null)?.toLongOrNull() ?: 6L
        val last = p.getLong("sync_last", 0L)
        if (!force && System.currentTimeMillis() - last < hours * 3_600_000L) return
        if (size(app) == 0 || sending) return
        sending = true
        thread {
            try { send(app) } finally { sending = false }
        }
    }

    private fun send(ctx: Context) {
        val p = prefs(ctx)
        val url = p.getString("url", null) ?: return
        val key = p.getString("key", null) ?: return
        val token = p.getString("device_token", null) ?: return
        val events = synchronized(this) { try { JSONArray(p.getString(KEY, "[]")) } catch (e: Exception) { JSONArray() } }
        val n = events.length()
        if (n == 0) return
        try {
            val conn = URL("$url/functions/v1/api").openConnection() as HttpURLConnection
            try {
                conn.requestMethod = "POST"
                conn.connectTimeout = 8000
                conn.readTimeout = 15000
                conn.doOutput = true
                conn.setRequestProperty("Content-Type", "application/json")
                conn.setRequestProperty("apikey", key)
                conn.setRequestProperty("x-device-token-call", "1")
                val body = JSONObject().put("action", "cid_sync").put("device_token", token).put("events", events)
                conn.outputStream.use { it.write(body.toString().toByteArray()) }
                val code = conn.responseCode
                CrLog.add(ctx, "🔄 sync $n → $code")
                // Sent (or refused for good): drop what was sent; newer events stay for next time.
                if (code == 200 || code == 400) {
                    synchronized(this) {
                        val now = try { JSONArray(p.getString(KEY, "[]")) } catch (e: Exception) { JSONArray() }
                        val left = JSONArray()
                        for (i in n until now.length()) left.put(now.get(i))
                        p.edit().putString(KEY, left.toString()).putLong("sync_last", System.currentTimeMillis()).apply()
                    }
                }
                if (code == 200) {
                    val res = JSONObject(conn.inputStream.bufferedReader().use { it.readText() })
                    if (res.has("points")) p.edit().putString("text_points_server", res.optInt("points").toString()).apply()
                }
            } finally {
                conn.disconnect()
            }
        } catch (e: Exception) {
            CrLog.add(ctx, "🔄 sync error ${e.javaClass.simpleName}")
        }
    }
}
