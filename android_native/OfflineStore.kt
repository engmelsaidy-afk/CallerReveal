package com.callerid.callerid

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

// What the phone knows about callers when there is no internet during a call:
// 1. The spam list downloaded from the server once a day (short hashes only, no names).
// 2. The last callers this phone looked up (kept only on this phone).
object OfflineStore {
    class Entry(val name: String?, val confirmed: Boolean, val score: Int, val reports: Int, val reason: String?)

    private const val CACHE = "callerreveal_cache"
    private const val CACHE_MAX = 300
    @Volatile private var list: HashMap<String, Entry>? = null

    // Same as the server: sha256("cr-offline-v1:+E164"), first 16 hex characters.
    fun key(e164: String): String {
        val d = MessageDigest.getInstance("SHA-256").digest("cr-offline-v1:$e164".toByteArray())
        return d.joinToString("") { "%02x".format(it) }.substring(0, 16)
    }

    private fun file(ctx: Context) = File(ctx.filesDir, "offline_list.json")

    // items: [[hash, score, reports, reason], ...]
    fun saveList(ctx: Context, itemsJson: String) {
        val tmp = File(ctx.filesDir, "offline_list.tmp")
        tmp.writeText(itemsJson)
        tmp.renameTo(file(ctx))
        ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE).edit()
            .putLong("offline_updated", System.currentTimeMillis()).apply()
        list = null
    }

    fun info(ctx: Context): Map<String, Any> {
        val prefs = ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
        return mapOf("updated" to prefs.getLong("offline_updated", 0L), "count" to (load(ctx)?.size ?: 0))
    }

    private fun load(ctx: Context): HashMap<String, Entry>? {
        list?.let { return it }
        val f = file(ctx)
        if (!f.exists()) return null
        return try {
            val arr = JSONArray(f.readText())
            val map = HashMap<String, Entry>(arr.length() * 2)
            for (i in 0 until arr.length()) {
                val it = arr.getJSONArray(i)
                map[it.getString(0)] = Entry(null, false, it.optInt(1), it.optInt(2),
                    it.optString(3).takeIf { r -> r.isNotBlank() })
            }
            list = map
            map
        } catch (e: Exception) {
            null
        }
    }

    // Remember what the server said about this caller (for a later call with no internet).
    fun remember(ctx: Context, e164: String, name: String?, confirmed: Boolean, score: Int, reports: Int, reason: String?) {
        val prefs = ctx.getSharedPreferences(CACHE, Context.MODE_PRIVATE)
        val e = prefs.edit()
        if (prefs.all.size >= CACHE_MAX) {
            prefs.all.entries
                .sortedBy { (it.value as? String)?.let { v -> JSONObject(v).optLong("t") } ?: 0L }
                .take(prefs.all.size - CACHE_MAX + 1)
                .forEach { e.remove(it.key) }
        }
        e.putString(key(e164), JSONObject()
            .put("n", name ?: "").put("c", confirmed).put("s", score).put("r", reports)
            .put("why", reason ?: "").put("t", System.currentTimeMillis()).toString())
        e.apply()
    }

    fun find(ctx: Context, e164: String): Entry? {
        val k = key(e164)
        ctx.getSharedPreferences(CACHE, Context.MODE_PRIVATE).getString(k, null)?.let {
            return try {
                val o = JSONObject(it)
                Entry(o.optString("n").takeIf { n -> n.isNotBlank() }, o.optBoolean("c"),
                    o.optInt("s"), o.optInt("r"), o.optString("why").takeIf { w -> w.isNotBlank() })
            } catch (e: Exception) {
                null
            }
        }
        return load(ctx)?.get(k)
    }

    fun clear(ctx: Context) {
        ctx.getSharedPreferences(CACHE, Context.MODE_PRIVATE).edit().clear().apply()
    }
}
