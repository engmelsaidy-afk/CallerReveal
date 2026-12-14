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

    fun show(context: Context, kind: Kind, title: String, line1: String, line2: String?, hint: String? = null): Boolean {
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
                card.addView(text("اضغط للإخفاء", 10f, false, 0.7f))
                card.setOnClickListener { hide(app) }

                val params = WindowManager.LayoutParams(
                    WindowManager.LayoutParams.MATCH_PARENT,
                    WindowManager.LayoutParams.WRAP_CONTENT,
                    WindowManager.LayoutParams.TYPE_APPLICATION_OVERLAY,
                    WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                        WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED or
                        WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN,
                    PixelFormat.TRANSLUCENT
                ).apply {
                    gravity = Gravity.TOP
                    x = 0
                    y = dp(90)
                    horizontalMargin = 0.04f
                }
                wm.addView(card, params)
                current = card
                main.postDelayed({ hide(app) }, 25_000)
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
