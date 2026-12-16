package com.callerid.callerid

import android.content.Context
import org.json.JSONArray
import org.json.JSONObject

// The calls CallerReveal checked (numbers not in the contacts), newest first, kept only on this phone.
object CallHistory {
    private const val KEY = "call_history"
    private const val MAX = 100

    // kind: spam | suspicious | confirmed | unconfirmed | unknown | blocked | hidden | no_internet
    @Synchronized
    fun add(ctx: Context, number: String?, kind: String, name: String?) {
        val prefs = ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
        val old = try { JSONArray(prefs.getString(KEY, "[]")) } catch (e: Exception) { JSONArray() }
        val out = JSONArray()
        out.put(JSONObject().put("number", number ?: "").put("kind", kind).put("name", name ?: "")
            .put("time", System.currentTimeMillis()))
        for (i in 0 until minOf(old.length(), MAX - 1)) out.put(old.get(i))
        prefs.edit().putString(KEY, out.toString()).apply()
    }

    fun read(ctx: Context): String =
        ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE).getString(KEY, "[]") ?: "[]"

    fun clear(ctx: Context) {
        ctx.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE).edit().remove(KEY).apply()
    }
}
