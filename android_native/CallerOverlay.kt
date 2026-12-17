package com.callerid.callerid

import android.content.Context
import android.graphics.Color
import android.graphics.PixelFormat
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.TypedValue
import android.view.Gravity
import android.view.View
import android.view.WindowManager
import android.widget.LinearLayout
import android.widget.TextView
import kotlin.concurrent.thread

// Colored card shown on top of the incoming call screen.
// Needs "Display over other apps"; without it the app falls back to a notification.
object CallerOverlay {
    enum class Kind(val color: Int) {
        SPAM(Color.parseColor("#C62828")),        // red: spam score >= 60
        SUSPICIOUS(Color.parseColor("#EF6C00")),  // orange: 25-59
        CONFIRMED(Color.parseColor("#2E7D32")),   // green: confirmed name
        UNCONFIRMED(Color.parseColor("#546E7A")), // gray: unconfirmed / little data
    }

    private var current: View? = null
    private val main = Handler(Looper.getMainLooper())

    fun allowed(context: Context): Boolean =
        Build.VERSION.SDK_INT < Build.VERSION_CODES.M || Settings.canDrawOverlays(context)

    // number: when set, the card has an "add the name" button that opens this number in the app.
    // afterCall: centered card shown when the call ends ("who was it? add the name").
    fun show(context: Context, kind: Kind, title: String, line1: String, line2: String?,
             hint: String? = null, number: String? = null, afterCall: Boolean = false,
             actionLabel: String = "✏️ أضف اسمه", addName: Boolean = false,
             prefill: String? = null): Boolean {
        if (!allowed(context) || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        main.post {
            try {
                hide(context)
                val app = context.applicationContext
                val wm = app.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                fun dp(v: Int) = TypedValue.applyDimension(
                    TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), app.resources.displayMetrics).toInt()

                val card = LinearLayout(app).apply {
                    orientation = LinearLayout.VERTICAL
                    layoutDirection = View.LAYOUT_DIRECTION_RTL
                    setPadding(dp(18), dp(14), dp(18), dp(14))
                    background = GradientDrawable().apply {
                        cornerRadius = dp(18).toFloat()
                        setColor(kind.color)
                    }
                    elevation = dp(8).toFloat()
                }
                fun text(t: String, size: Float, bold: Boolean, alpha: Float = 1f) = TextView(app).apply {
                    text = t
                    setTextColor(Color.WHITE)
                    this.alpha = alpha
                    textSize = size
                    if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
                    textDirection = View.TEXT_DIRECTION_ANY_RTL
                }
                card.addView(text("CallerReveal", 11f, false, 0.8f))
                card.addView(text(title, 20f, true))
                card.addView(text(line1, 14f, false, 0.95f))
                if (!line2.isNullOrBlank()) card.addView(text(line2, 13f, false, 0.9f))
                if (!hint.isNullOrBlank()) card.addView(text(hint, 13f, true, 0.95f))
                // Buttons: "add the name" (for numbers without a confirmed name) and close.
                val row = LinearLayout(app).apply {
                    orientation = LinearLayout.HORIZONTAL
                    layoutDirection = View.LAYOUT_DIRECTION_RTL
                    setPadding(0, dp(10), 0, 0)
                }
                fun button(label: String, onTap: () -> Unit) = TextView(app).apply {
                    text = label
                    setTextColor(Color.WHITE)
                    textSize = 14f
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    setPadding(dp(14), dp(8), dp(14), dp(8))
                    background = GradientDrawable().apply {
                        cornerRadius = dp(20).toFloat()
                        setColor(Color.argb(60, 255, 255, 255))
                    }
                    setOnClickListener { onTap() }
                }
                if (number != null) {
                    row.addView(button(actionLabel) {
                        hide(app)
                        app.packageManager.getLaunchIntentForPackage(app.packageName)?.let {
                            it.flags = android.content.Intent.FLAG_ACTIVITY_NEW_TASK or
                                android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP
                            it.putExtra("open_number", number)
                            if (addName) it.putExtra("open_action", "add_name")
                            if (prefill != null) it.putExtra("open_name", prefill)
                            app.startActivity(it)
                        }
                    })
                    row.addView(View(app), LinearLayout.LayoutParams(dp(10), 1))
                }
                row.addView(button(if (afterCall) "لأ شكرًا" else "✕") { hide(app) })
                card.addView(row)

                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = if (afterCall) Gravity.CENTER else Gravity.TOP
                    x = 0
                    // Below the system's incoming-call banner (which sits at the top).
                    // The user can drag it; the last place is remembered.
                    val screenH = app.resources.displayMetrics.heightPixels
                    y = if (afterCall) 0 else app.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
                        .getInt("overlay_y", (screenH * 0.45).toInt())
                        .coerceIn(dp(40), screenH - dp(220))
                    horizontalMargin = 0.04f
                }

                // Drag up/down.
                var startY = 0
                var touchY = 0f
                if (!afterCall) card.setOnTouchListener { _, ev ->
                    when (ev.action) {
                        android.view.MotionEvent.ACTION_DOWN -> {
                            startY = params.y; touchY = ev.rawY; true
                        }
                        android.view.MotionEvent.ACTION_MOVE -> {
                            params.y = (startY + (ev.rawY - touchY)).toInt()
                                .coerceIn(0, app.resources.displayMetrics.heightPixels - dp(200))
                            try { wm.updateViewLayout(card, params) } catch (e: Exception) {}
                            true
                        }
                        android.view.MotionEvent.ACTION_UP -> {
                            app.getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
                                .edit().putInt("overlay_y", params.y).apply()
                            true
                        }
                        else -> false
                    }
                }

                wm.addView(card, params)
                current = card
                // Stays after the call so "add the name" can be used; closes by itself later.
                val shownCard = card
                main.postDelayed({ if (current === shownCard) hide(app) },
                    if (afterCall) 60_000L else if (number != null) 120_000L else 30_000L)
            } catch (e: Exception) {
                CrLog.add(context, "overlay error ${e.javaClass.simpleName}")
            }
        }
        return true
    }

    // After a call from a number with a name: "Was it <name>? 👍 / 👎".
    // 👍 sends "correct"; 👎 sends "wrong" and then offers to suggest the right name in the app.
    fun showVote(context: Context, number: String, name: String, nameId: Long): Boolean {
        if (!allowed(context) || Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        main.post {
            try {
                hide(context)
                val app = context.applicationContext
                val wm = app.getSystemService(Context.WINDOW_SERVICE) as WindowManager
                fun dp(v: Int) = TypedValue.applyDimension(
                    TypedValue.COMPLEX_UNIT_DIP, v.toFloat(), app.resources.displayMetrics).toInt()
                val card = LinearLayout(app).apply {
                    orientation = LinearLayout.VERTICAL
                    layoutDirection = View.LAYOUT_DIRECTION_RTL
                    setPadding(dp(18), dp(14), dp(18), dp(14))
                    background = GradientDrawable().apply {
                        cornerRadius = dp(18).toFloat()
                        setColor(Kind.UNCONFIRMED.color)
                    }
                    elevation = dp(8).toFloat()
                }
                fun text(t: String, size: Float, bold: Boolean, alpha: Float = 1f) = TextView(app).apply {
                    text = t
                    setTextColor(Color.WHITE)
                    this.alpha = alpha
                    textSize = size
                    if (bold) setTypeface(typeface, android.graphics.Typeface.BOLD)
                    textDirection = View.TEXT_DIRECTION_ANY_RTL
                }
                fun button(label: String, size: Float = 14f, onTap: () -> Unit) = TextView(app).apply {
                    text = label
                    setTextColor(Color.WHITE)
                    textSize = size
                    setTypeface(typeface, android.graphics.Typeface.BOLD)
                    setPadding(dp(16), dp(8), dp(16), dp(8))
                    background = GradientDrawable().apply {
                        cornerRadius = dp(20).toFloat()
                        setColor(Color.argb(60, 255, 255, 255))
                    }
                    setOnClickListener { onTap() }
                }
                fun row(vararg views: View) = LinearLayout(app).apply {
                    orientation = LinearLayout.HORIZONTAL
                    layoutDirection = View.LAYOUT_DIRECTION_RTL
                    setPadding(0, dp(10), 0, 0)
                    views.forEachIndexed { i, v ->
                        if (i > 0) addView(View(app), LinearLayout.LayoutParams(dp(10), 1))
                        addView(v)
                    }
                }
                fun page(title: String, line: String?, buttons: LinearLayout?) {
                    card.removeAllViews()
                    card.addView(text("CallerReveal", 11f, false, 0.8f))
                    card.addView(text(title, 20f, true))
                    if (!line.isNullOrBlank()) card.addView(text(line, 14f, false, 0.95f))
                    if (buttons != null) card.addView(buttons)
                }
                fun closeSoon(ms: Long) {
                    val shown = card
                    main.postDelayed({ if (current === shown) hide(app) }, ms)
                }
                fun openAddName() {
                    hide(app)
                    app.packageManager.getLaunchIntentForPackage(app.packageName)?.let {
                        it.flags = android.content.Intent.FLAG_ACTIVITY_NEW_TASK or
                            android.content.Intent.FLAG_ACTIVITY_CLEAR_TOP
                        it.putExtra("open_number", number)
                        it.putExtra("open_action", "add_name")
                        app.startActivity(it)
                    }
                }
                fun vote(v: String) {
                    page(if (v == "correct") "شكرًا! 👍" else "تمام 👎",
                        "بنسجّل رأيك…", null)
                    thread {
                        val ok = ScreeningService.sendVote(app, number, nameId, v)
                        main.post {
                            if (current !== card) return@post
                            if (!ok) {
                                page("مقدرناش نسجّل رأيك", "اتأكد إن الإنترنت شغال", row(button("✕") { hide(app) }))
                                closeSoon(8_000L)
                            } else if (v == "correct") {
                                page("شكرًا! 👍", "صوتك بيساعد الناس تعرف مين بيكلمهم", null)
                                closeSoon(2_500L)
                            } else {
                                page("تحب تقترح الاسم الصح؟", "لو عارف صاحب الرقم، اكتب اسمه وساعد غيرك",
                                    row(button("✏️ اقترح الاسم") { openAddName() }, button("لأ شكرًا") { hide(app) }))
                                closeSoon(60_000L)
                            }
                        }
                    }
                }
                page("اللي كلمك كان $name؟", ScreeningService.display(number),
                    row(button("👍 أيوه", 16f) { vote("correct") },
                        button("👎 لأ", 16f) { vote("wrong") },
                        button("✕") { hide(app) }))

                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.CENTER
                    horizontalMargin = 0.04f
                }
                wm.addView(card, params)
                current = card
                closeSoon(60_000L)
            } catch (e: Exception) {
                CrLog.add(context, "overlay error ${e.javaClass.simpleName}")
            }
        }
        return true
    }

    fun hide(context: Context) {
        val v = current ?: return
        current = null
        try {
            val wm = context.applicationContext.getSystemService(Context.WINDOW_SERVICE) as WindowManager
            wm.removeView(v)
        } catch (e: Exception) {
        }
    }
}
