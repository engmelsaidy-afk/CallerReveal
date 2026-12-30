package com.callerid.callerid

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject
import java.io.File
import java.security.MessageDigest

// What the phone knows about callers without asking the server:
// 1. The file downloaded from the server: spam numbers and business names
//    (short hashes only, no personal names). Whole every few days, changes in between.
// 2. The last callers this phone looked up (kept only on this phone). A caller seen
//    within cache_caller_hours is shown from here, without a request (note 57).
object OfflineStore {
    class Entry(val name: String?, val confirmed: Boolean, val score: Int, val reports: Int, val reason: String?,
                val nameId: Long = 0L, val time: Long = 0L)

    private const val CACHE = "callerreveal_cache"
    private const val CACHE_MAX = 300
    @Volatile private var list: HashMap<String, Entry>? = null

    // Same as the server: sha256("cr-offline-v1:+E164"), first 16 hex characters.
    fun key(e164: String): String {
        val d = MessageDigest.getInstance("SHA-256").digest("cr-offline-v1:$e164".toByteArray())
        return d.joinToString("") { "%02x".format(it) }.substring(0, 16)
    }

    private fun file(ctx: Context) = File(ctx.filesDir, "offline_list.json")

    private fun write(ctx: Context, arr: JSONArray) {
        val tmp = File(ctx.filesDir, "offline_list.tmp")
        tmp.writeText(arr.toString())
        tmp.renameTo(file(ctx))
        ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE).edit()
            .putLong("offline_updated", System.currentTimeMillis()).apply()
        list = null
    }

    // The whole file. items: [[hash, score, reports, reason, business name or null], ...]
    @Synchronized
    fun saveList(ctx: Context, itemsJson: String) {
        write(ctx, JSONArray(itemsJson))
    }

    // Changes since the last download: new or changed items, and hashes that left the file.
    @Synchronized
    fun mergeList(ctx: Context, itemsJson: String, removedJson: String) {
        val byKey = LinkedHashMap<String, JSONArray>()
        val f = file(ctx)
        if (f.exists()) {
            try {
                val old = JSONArray(f.readText())
                for (i in 0 until old.length()) old.getJSONArray(i).let { byKey[it.getString(0)] = it }
            } catch (e: Exception) {}
        }
        val removed = JSONArray(removedJson)
        for (i in 0 until removed.length()) byKey.remove(removed.getString(i))
        val items = JSONArray(itemsJson)
        for (i in 0 until items.length()) items.getJSONArray(i).let { byKey[it.getString(0)] = it }
        write(ctx, JSONArray(byKey.values))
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
                val business = if (it.length() > 4 && !it.isNull(4)) it.optString(4).takeIf { n -> n.isNotBlank() } else null
                map[it.getString(0)] = Entry(business, business != null, it.optInt(1), it.optInt(2),
                    it.optString(3).takeIf { r -> r.isNotBlank() })
            }
            list = map
            map
        } catch (e: Exception) {
            null
        }
    }

    // Remember what the server said about this caller (shown from here for a while, and with no internet).
    fun remember(ctx: Context, e164: String, name: String?, confirmed: Boolean, score: Int, reports: Int,
                 reason: String?, nameId: Long = 0L) {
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
            .put("why", reason ?: "").put("id", nameId).put("t", System.currentTimeMillis()).toString())
        e.apply()
    }

    private fun cached(ctx: Context, e164: String): Entry? {
        val s = ctx.getSharedPreferences(CACHE, Context.MODE_PRIVATE).getString(key(e164), null) ?: return null
        return try {
            val o = JSONObject(s)
            Entry(o.optString("n").takeIf { n -> n.isNotBlank() }, o.optBoolean("c"),
                o.optInt("s"), o.optInt("r"), o.optString("why").takeIf { w -> w.isNotBlank() },
                o.optLong("id"), o.optLong("t"))
        } catch (e: Exception) {
            null
        }
    }

    // A caller this phone looked up within cache_caller_hours (a setting from the server).
    fun recent(ctx: Context, e164: String): Entry? {
        val hours = ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
            .getString("text_cfg_cache_caller_hours", null)?.toLongOrNull() ?: 24L
        val c = cached(ctx, e164) ?: return null
        // A caller we knew nothing about is asked again: someone may have named it since.
        if (c.name == null && c.score < 25) return null
        return if (System.currentTimeMillis() - c.time < hours * 3_600_000L) c else null
    }

    // After I suggest a name, vote, report or block in the app: the next call asks the server.
    fun forget(ctx: Context, e164: String) {
        ctx.getSharedPreferences(CACHE, Context.MODE_PRIVATE).edit().remove(key(e164)).apply()
    }

    // The file: spam numbers and business names.
    fun fromFile(ctx: Context, e164: String): Entry? = load(ctx)?.get(key(e164))

    // Anything the phone knows (used when the server can't be reached).
    fun find(ctx: Context, e164: String): Entry? = cached(ctx, e164) ?: fromFile(ctx, e164)

    fun clear(ctx: Context) {
        ctx.getSharedPreferences(CACHE, Context.MODE_PRIVATE).edit().clear().apply()
    }
}
