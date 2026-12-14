package com.callerid.callerid

import android.content.Context
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

// Diagnostic log shared by the app and the caller ID service (a small text file).
// Keeps the last 300 lines. Phone numbers are written masked (last 3 digits only).
object CrLog {
    private const val FILE = "cr_log.txt"
    private const val MAX_LINES = 300
    private val lock = Any()

    fun mask(number: String): String {
        val d = number.filter { it.isDigit() }
        return if (d.length <= 3) "•••" else "•••" + d.takeLast(3)
    }

    private fun stamp(): String = SimpleDateFormat("dd/MM HH:mm:ss", Locale.US).format(Date())

    // From the service: adds the time itself.
    fun add(context: Context, message: String) = appendLine(context, "${stamp()}  $message")

    // From the app: the line already has its time.
    fun appendLine(context: Context, line: String) {
        synchronized(lock) {
            try {
                val f = File(context.filesDir, FILE)
                val lines = if (f.exists()) f.readLines().toMutableList() else mutableListOf()
                lines.add(line.replace('\n', ' '))
                val keep = if (lines.size > MAX_LINES) lines.takeLast(MAX_LINES) else lines
                f.writeText(keep.joinToString("\n") + "\n")
            } catch (e: Exception) {
                // Logging must never break the app.
            }
        }
    }

    fun read(context: Context): String = synchronized(lock) {
        try {
            val f = File(context.filesDir, FILE)
            if (f.exists()) f.readText() else ""
        } catch (e: Exception) {
            ""
        }
    }

    fun clear(context: Context) = synchronized(lock) {
        try {
            File(context.filesDir, FILE).delete()
        } catch (e: Exception) {
        }
    }
}
