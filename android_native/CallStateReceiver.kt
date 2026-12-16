package com.callerid.callerid

import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.telephony.TelephonyManager

// When a call ends, ask about the caller if their number has no confirmed name:
// "Who was it? Add the name" (unknown number) or "Was it <name>?" (unconfirmed name).
// ScreeningService remembers the call; this runs on every phone state change
// (needs READ_PHONE_STATE).
class CallStateReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (intent.action != TelephonyManager.ACTION_PHONE_STATE_CHANGED) return
        if (intent.getStringExtra(TelephonyManager.EXTRA_STATE) != TelephonyManager.EXTRA_STATE_IDLE) return

        val prefs = context.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
        val number = prefs.getString("ac_number", null) ?: return
        val name = prefs.getString("ac_name", "") ?: ""
        val prefill = prefs.getString("ac_prefill", "")?.takeIf { it.isNotBlank() }
        val time = prefs.getLong("ac_time", 0L)
        // Once only (Android may send IDLE twice).
        prefs.edit().remove("ac_number").remove("ac_name").remove("ac_prefill").remove("ac_time").apply()
        if (System.currentTimeMillis() - time > 30 * 60_000L) return

        CallerOverlay.hide(context)
        val shown = if (name.isBlank()) {
            CallerOverlay.show(
                context, CallerOverlay.Kind.UNCONFIRMED,
                "مين اللي كلمك؟", ScreeningService.display(number), null,
                "تعرف صاحبه؟ أضف اسمه وساعد غيرك 🙌", number,
                afterCall = true, actionLabel = "✏️ أضف اسمه", addName = true, prefill = prefill,
            )
        } else {
            CallerOverlay.show(
                context, CallerOverlay.Kind.UNCONFIRMED,
                "اللي كلمك كان $name؟", ScreeningService.display(number), "الاسم ده لسه مش مؤكد",
                "أكّد الاسم أو صحّحه وساعد غيرك", number,
                afterCall = true, actionLabel = "✓ أكّد / صحّح",
            )
        }
        CrLog.add(context, "📴 ${CrLog.mask(number)} after-call ${if (shown) "card" else "notification"}")
        if (!shown) ScreeningService.askForName(context, number)
    }
}
