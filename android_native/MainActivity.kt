package com.callerid.callerid

import android.Manifest
import android.app.role.RoleManager
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.os.Build
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

// Bridge between the Flutter app and Android: caller ID role, notifications,
// and the settings the call screening service needs (it runs without the app).
class MainActivity : FlutterActivity() {
    private val roleRequest = 4101
    private var pendingRole: MethodChannel.Result? = null

    // Number from the "who called you? add the name" notification.
    private var pendingNumber: String? = null
    // "add_name": open the add-name box right away.
    private var pendingAction: String? = null
    // Name to put in the add-name box (from the mobile network), if any.
    private var pendingName: String? = null

    override fun onCreate(savedInstanceState: android.os.Bundle?) {
        pendingNumber = intent?.getStringExtra("open_number")
        pendingAction = intent?.getStringExtra("open_action")
        pendingName = intent?.getStringExtra("open_name")
        super.onCreate(savedInstanceState)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        intent.getStringExtra("open_number")?.let {
            pendingNumber = it
            pendingAction = intent.getStringExtra("open_action")
            pendingName = intent.getStringExtra("open_name")
        }
    }

    private val otherCallerApps = mapOf(
        "com.truecaller" to "Truecaller",
        "app.source.getcontact" to "Getcontact",
    )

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
                            "overlay" to CallerOverlay.allowed(this),
                            "phoneState" to ScreeningService.phoneStateAllowed(this),
                            "battery" to batteryUnrestricted(),
                            "onboarded" to prefs.getBoolean("onboarded", false),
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
                    "log" -> {
                        CrLog.appendLine(this, call.argument<String>("line") ?: "")
                        result.success(null)
                    }
                    "readLog" -> result.success(CrLog.read(this))
                    "clearLog" -> {
                        CrLog.clear(this); result.success(null)
                    }
                    "deviceInfo" -> result.success(
                        mapOf(
                            "model" to "${Build.MANUFACTURER} ${Build.MODEL}",
                            "android" to Build.VERSION.RELEASE,
                            "sdk" to Build.VERSION.SDK_INT,
                            "caller_id" to roleHeld(),
                            "overlay" to CallerOverlay.allowed(this),
                            "notifications" to notificationsAllowed(),
                            "phone_state" to ScreeningService.phoneStateAllowed(this),
                            "battery_unrestricted" to batteryUnrestricted(),
                            "offline" to OfflineStore.info(this),
                        )
                    )
                    "takePendingNumber" -> {
                        result.success(pendingNumber); pendingNumber = null
                    }
                    "takePendingAction" -> {
                        result.success(pendingAction); pendingAction = null
                    }
                    "takePendingName" -> {
                        result.success(pendingName); pendingName = null
                    }
                    "callHistory" -> result.success(CallHistory.read(this))
                    "clearHistory" -> {
                        CallHistory.clear(this); result.success(null)
                    }
                    "requestPhoneState" -> {
                        if (!ScreeningService.phoneStateAllowed(this)) {
                            requestPermissions(arrayOf(Manifest.permission.READ_PHONE_STATE), 4103)
                        }
                        result.success(null)
                    }
                    "setOnboarded" -> {
                        prefs.edit().putBoolean("onboarded", true).apply()
                        result.success(null)
                    }
                    "settings" -> result.success(
                        mapOf("blockHidden" to prefs.getBoolean("block_hidden", false))
                    )
                    "setBlockHidden" -> {
                        prefs.edit().putBoolean("block_hidden", call.argument<Boolean>("on") == true).apply()
                        result.success(null)
                    }
                    "testOverlay" -> {
                        val kind = CallerOverlay.Kind.valueOf(call.argument<String>("kind") ?: "UNCONFIRMED")
                        val shown = CallerOverlay.show(
                            this, kind,
                            call.argument<String>("title") ?: "",
                            call.argument<String>("line1") ?: "",
                            call.argument<String>("line2"),
                            call.argument<String>("hint"),
                        )
                        result.success(shown)
                    }
                    "otherCallerApps" -> {
                        val found = otherCallerApps.filter { (pkg, _) ->
                            try {
                                packageManager.getPackageInfo(pkg, 0); true
                            } catch (e: Exception) {
                                false
                            }
                        }.map { (pkg, name) -> mapOf("package" to pkg, "name" to name) }
                        result.success(found)
                    }
                    "openAppSettings" -> {
                        val pkg = call.argument<String>("package") ?: packageName
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$pkg")))
                        result.success(null)
                    }
                    // Which app is the phone (dialer) app. If it's Truecaller, its call screen covers ours.
                    "defaultDialer" -> {
                        val tm = getSystemService(android.telecom.TelecomManager::class.java)
                        result.success(tm?.defaultDialerPackage)
                    }
                    // "Display over other apps" list, to turn it off for Truecaller / Getcontact.
                    "openOverlayList" -> {
                        try {
                            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION,
                                Uri.parse("package:" + (call.argument<String>("package") ?: packageName))))
                        } catch (e: Exception) {
                            startActivity(Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION))
                        }
                        result.success(null)
                    }
                    "getFlag" -> result.success(prefs.getBoolean("flag_" + call.argument<String>("key"), false))
                    "setFlag" -> {
                        prefs.edit().putBoolean("flag_" + call.argument<String>("key"),
                            call.argument<Boolean>("on") == true).apply()
                        result.success(null)
                    }
                    // Invite: image + text to WhatsApp (its picker offers "My status", groups, chats).
                    "shareWhatsApp" -> result.success(shareWhatsApp(
                        call.argument<String>("text") ?: "", call.argument<ByteArray>("image")))
                    "openDefaultApps" -> {
                        startActivity(Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS))
                        result.success(null)
                    }
                    "requestOverlay" -> {
                        if (!CallerOverlay.allowed(this) && Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
                            startActivity(
                                Intent(Settings.ACTION_MANAGE_OVERLAY_PERMISSION, Uri.parse("package:$packageName"))
                            )
                        }
                        result.success(null)
                    }
                    // Battery "Unrestricted", so Samsung doesn't cut the internet during calls.
                    "openBattery" -> {
                        startActivity(Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.parse("package:$packageName")))
                        result.success(null)
                    }
                    "saveOffline" -> {
                        val items = call.argument<String>("items") ?: "[]"
                        Thread { OfflineStore.saveList(this, items) }.start()
                        result.success(null)
                    }
                    "mergeOffline" -> {
                        val items = call.argument<String>("items") ?: "[]"
                        val removed = call.argument<String>("removed") ?: "[]"
                        Thread { OfflineStore.mergeList(this, items, removed) }.start()
                        result.success(null)
                    }
                    "syncNow" -> {
                        SyncQueue.flushIfDue(this, force = call.argument<Boolean>("force") ?: true)
                        result.success(SyncQueue.size(this))
                    }
                    "forgetCaller" -> {
                        ScreeningService.toE164(call.argument<String>("number"))?.let { OfflineStore.forget(this, it) }
                        result.success(null)
                    }
                    "offlineInfo" -> result.success(OfflineStore.info(this))
                    "getText" -> result.success(prefs.getString("text_" + call.argument<String>("key"), null))
                    "setText" -> {
                        prefs.edit().putString("text_" + call.argument<String>("key"), call.argument<String>("value")).apply()
                        result.success(null)
                    }
                    "clear" -> {
                        val theme = prefs.getString("text_theme", null)
                        prefs.edit().clear().apply()
                        if (theme != null) prefs.edit().putString("text_theme", theme).apply()
                        OfflineStore.clear(this)
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun installed(pkg: String) = try {
        packageManager.getPackageInfo(pkg, 0); true
    } catch (e: Exception) {
        false
    }

    private fun shareWhatsApp(text: String, image: ByteArray?): Boolean {
        val send = Intent(Intent.ACTION_SEND).apply {
            putExtra(Intent.EXTRA_TEXT, text)
            if (image != null) {
                val dir = java.io.File(cacheDir, "share").apply { mkdirs() }
                java.io.File(dir, "invite.jpg").writeBytes(image)
                putExtra(Intent.EXTRA_STREAM, Uri.parse("content://$packageName.crshare/invite.jpg"))
                type = "image/jpeg"
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            } else {
                type = "text/plain"
            }
        }
        val wa = listOf("com.whatsapp", "com.whatsapp.w4b").firstOrNull { installed(it) }
        return try {
            if (wa != null) startActivity(send.setPackage(wa))
            else startActivity(Intent.createChooser(send, "ابعت الدعوة"))
            true
        } catch (e: Exception) {
            false
        }
    }

    private fun batteryUnrestricted(): Boolean {
        val pm = getSystemService(android.os.PowerManager::class.java) ?: return true
        return pm.isIgnoringBatteryOptimizations(packageName)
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
