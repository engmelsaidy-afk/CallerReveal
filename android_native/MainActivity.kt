package com.callerid.callerid

import android.Manifest
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.os.Build
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Bridge between the Flutter app and Android: caller ID role, notifications,
// and the settings the call screening service needs (it runs without the app).
class MainActivity : FlutterActivity() {
    private val roleRequest = 4101
    private var pendingRole: MethodChannel.Result? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "callerreveal/native")
            .setMethodCallHandler { call, result ->
                val prefs = getSharedPreferences(ScreeningService.PREFS, Context.MODE_PRIVATE)
                when (call.method) {
                    "status" -> result.success(
                        mapOf(
                            "supported" to (Build.VERSION.SDK_INT >= Build.VERSION_CODES.Q),
                            "role" to roleHeld(),
                            "notifications" to notificationsAllowed(),
                            "configured" to (prefs.getString("device_token", null) != null),
                            "lastTime" to prefs.getLong("last_time", 0L),
                            "lastResult" to prefs.getString("last_result", null),
                        )
                    )
                    "requestRole" -> requestRole(result)
                    "requestNotifications" -> {
                        if (Build.VERSION.SDK_INT >= 33 && !notificationsAllowed()) {
                            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 4102)
                        }
                        result.success(null)
                    }
                    "saveConfig" -> {
                        prefs.edit()
                            .putString("url", call.argument<String>("url"))
                            .putString("key", call.argument<String>("key"))
                            .putString("device_token", call.argument<String>("deviceToken"))
                            .apply()
                        result.success(null)
                    }
                    "saveBlocked" -> {
                        val numbers = call.argument<List<String>>("numbers") ?: emptyList()
                        prefs.edit().putStringSet("blocked", numbers.toSet()).apply()
                        result.success(null)
                    }
                    "deviceToken" -> result.success(prefs.getString("device_token", null))
                    "clear" -> {
                        prefs.edit().clear().apply()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun roleHeld(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) return false
        val rm = getSystemService(RoleManager::class.java) ?: return false
        return rm.isRoleHeld(RoleManager.ROLE_CALL_SCREENING)
    }

    private fun notificationsAllowed(): Boolean =
        Build.VERSION.SDK_INT < 33 ||
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED

    private fun requestRole(result: MethodChannel.Result) {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.Q) {
            result.success(false); return
        }
        if (roleHeld()) {
            result.success(true); return
        }
        val rm = getSystemService(RoleManager::class.java)
        if (rm == null || !rm.isRoleAvailable(RoleManager.ROLE_CALL_SCREENING)) {
            result.success(false); return
        }
        pendingRole = result
        startActivityForResult(rm.createRequestRoleIntent(RoleManager.ROLE_CALL_SCREENING), roleRequest)
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode == roleRequest) {
            pendingRole?.success(roleHeld())
            pendingRole = null
        }
    }
}
