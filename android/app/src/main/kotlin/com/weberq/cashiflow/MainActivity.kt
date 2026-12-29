package com.weberq.cashiflow

import android.content.ComponentName
import android.content.Intent
import android.app.Activity
import android.net.Uri
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.service.notification.NotificationListenerService
import android.text.TextUtils
import android.content.Context
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import org.json.JSONArray
import org.json.JSONObject

class MainActivity : FlutterActivity() {
    private val UPI_CHANNEL = "com.weberq.cashiflow/upi"
    private val PICK_BACKUP_FOLDER = 4021

    /** Answered once the folder picker returns. */
    private var pendingFolderResult: MethodChannel.Result? = null
    private val NOTIF_CHANNEL = "com.weberq.cashiflow/notifications"
    private val ACCESS_CHANNEL = "com.weberq.cashiflow/access"
    private val mainHandler = Handler(Looper.getMainLooper())

    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        super.onActivityResult(requestCode, resultCode, data)
        if (requestCode != PICK_BACKUP_FOLDER) return

        val result = pendingFolderResult
        pendingFolderResult = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result?.success(null)
            return
        }
        // Without taking this, the grant dies with the process and the daily
        // copy silently stops reaching the folder.
        try {
            contentResolver.takePersistableUriPermission(
                uri,
                Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
            )
        } catch (e: Exception) {
            android.util.Log.e("MainActivity", "Could not hold on to the folder", e)
            result?.success(null)
            return
        }
        DailyBackup.setChosenFolder(applicationContext, uri)
        result?.success(DailyBackup.chosenFolderName(applicationContext) ?: uri.lastPathSegment)
    }

    override fun onResume() {
        super.onResume()
        NotificationQueue.setAppInForeground(applicationContext, true)
        BackgroundScreener.shutdown()
        // Idempotent, and KEEP means an existing schedule is left alone.
        DailyBackup.schedule(applicationContext)
        // Cheap insurance: if the binding was dropped while we were away, ask
        // for it back now rather than waiting for a reboot.
        requestListenerRebind()
    }

    override fun onPause() {
        super.onPause()
        NotificationQueue.setAppInForeground(applicationContext, false)
        // Let go of the model and the binding; the background isolate takes over
        // and there is no reason to hold a few hundred MB while we are away.
        LocalAiBridge.release()
    }

    /** Nudges Android to re-bind the notification listener. */
    private fun requestListenerRebind() {
        try {
            if (!isNotificationAccessGranted()) return
            NotificationListenerService.requestRebind(
                ComponentName(this, UpiNotificationListenerService::class.java)
            )
        } catch (e: Exception) {
            android.util.Log.e("MainActivity", "Rebind request failed", e)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)

        // On-device inference, available to the UI isolate.
        LocalAiBridge.register(applicationContext, flutterEngine.dartExecutor.binaryMessenger)

        // ── UPI Intent MethodChannel ──
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, UPI_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "launchUpi" -> handleLaunchUpi(call.argument("uri"), call.argument("package"), result)
                    "launchApp" -> handleLaunchApp(call.argument("package"), result)
                    "isNotificationAccessGranted" -> result.success(isNotificationAccessGranted())
                    "requestNotificationAccess" -> {
                        openNotificationAccessSettings()
                        result.success(true)
                    }
                    "getPendingNotifications" -> handleGetPendingNotifications(result)
                    "removeQueuedNotification" -> handleRemoveQueuedNotification(call.argument("id"), result)
                    // Lets the notification listener launch Dart with no
                    // Activity, so captures are screened while the app is shut.
                    "registerBackgroundEntrypoint" -> {
                        val handle = call.argument<Any>("handle")
                        val raw = when (handle) {
                            is Long -> handle
                            is Int -> handle.toLong()
                            is Number -> handle.toLong()
                            else -> 0L
                        }
                        if (raw == 0L) {
                            result.error("INVALID_ARGS", "handle is required", null)
                        } else {
                            BackgroundScreener.saveEntrypoint(applicationContext, raw)
                            result.success(true)
                        }
                    }
                    // The background isolate stands down while the app is open,
                    // where the UI isolate is already draining the queue.
                    "setAppForeground" -> {
                        val value = call.argument<Boolean>("value") ?: false
                        NotificationQueue.setAppInForeground(applicationContext, value)
                        if (value) BackgroundScreener.shutdown()
                        result.success(true)
                    }
                    // Accounts, categories and the chosen engine live in Hive,
                    // which the background isolate must not open. The app mirrors
                    // what the screener needs into shared prefs instead.
                    "setScreeningContext" -> {
                        val json = call.argument<String>("json") ?: "{}"
                        NotificationQueue.writeScreeningContext(applicationContext, json)
                        result.success(true)
                    }
                    "requestListenerRebind" -> {
                        requestListenerRebind()
                        result.success(true)
                    }
                    "backupStatus" -> result.success(DailyBackup.status(applicationContext))
                    "backupNow" -> {
                        // File copy of a few hundred KB; off the main thread all
                        // the same, since it touches storage.
                        Thread {
                            val ok = DailyBackup.run(applicationContext)
                            runOnUiThread { result.success(ok) }
                        }.start()
                    }
                    "pickBackupFolder" -> {
                        pendingFolderResult = result
                        try {
                            startActivityForResult(
                                Intent(Intent.ACTION_OPEN_DOCUMENT_TREE).addFlags(
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                                        Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION
                                ),
                                PICK_BACKUP_FOLDER,
                            )
                        } catch (e: Exception) {
                            pendingFolderResult = null
                            result.error("NO_PICKER", e.message, null)
                        }
                    }
                    "clearBackupFolder" -> {
                        DailyBackup.chosenFolder(applicationContext)?.let { uri ->
                            try {
                                contentResolver.releasePersistableUriPermission(
                                    uri,
                                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION,
                                )
                            } catch (_: Exception) {
                            }
                        }
                        DailyBackup.setChosenFolder(applicationContext, null)
                        result.success(true)
                    }
                    "restoreBackup" -> {
                        val day = call.argument<String>("day")
                        if (day == null) {
                            result.error("INVALID_ARGS", "day is required", null)
                        } else {
                            Thread {
                                val ok = DailyBackup.restore(applicationContext, day)
                                runOnUiThread { result.success(ok) }
                            }.start()
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // ── Which other apps may read the figures ──
        //
        // The store is Kotlin because FinanceProvider has to read it with the
        // app shut, from a binder thread, without opening Hive. Settings is
        // Dart. This channel is the only thing between them.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, ACCESS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "grants" -> result.success(AccessStore.grantsJson(applicationContext))
                    "requests" -> result.success(AccessStore.requestsJson(applicationContext))
                    "decide" -> {
                        val pkg = call.argument<String>("package")
                        val state = call.argument<String>("state")
                        if (pkg.isNullOrEmpty() || state.isNullOrEmpty()) {
                            result.error("INVALID_ARGS", "package and state are required", null)
                        } else {
                            AccessStore.decide(
                                applicationContext,
                                pkg,
                                call.argument<String>("label") ?: pkg,
                                state,
                                call.argument<List<String>>("tools") ?: emptyList(),
                            )
                            result.success(true)
                        }
                    }
                    "forget" -> {
                        val pkg = call.argument<String>("package")
                        if (pkg.isNullOrEmpty()) {
                            result.error("INVALID_ARGS", "package is required", null)
                        } else {
                            AccessStore.forget(applicationContext, pkg)
                            result.success(true)
                        }
                    }
                    else -> result.notImplemented()
                }
            }

        // ── Payment Notification EventChannel ──
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, NOTIF_CHANNEL)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    // Register the callback from the NotificationListenerService
                    UpiNotificationListenerService.onPaymentNotification = { paymentData ->
                        mainHandler.post {
                            events?.success(paymentData)
                        }
                    }
                }

                override fun onCancel(arguments: Any?) {
                    UpiNotificationListenerService.onPaymentNotification = null
                }
            })
    }

    private fun handleLaunchUpi(upiUri: String?, packageName: String?, result: MethodChannel.Result) {
        if (upiUri == null) {
            result.error("INVALID_ARGS", "UPI URI is required", null)
            return
        }

        try {
            val intent = Intent(Intent.ACTION_VIEW).apply {
                data = Uri.parse(upiUri)
                if (packageName != null) {
                    setPackage(packageName)
                }
            }

            if (intent.resolveActivity(packageManager) != null) {
                startActivity(intent)
                result.success(true)
            } else if (packageName != null) {
                // Fallback: let Android choose
                val fallbackIntent = Intent(Intent.ACTION_VIEW).apply {
                    data = Uri.parse(upiUri)
                }
                if (fallbackIntent.resolveActivity(packageManager) != null) {
                    val chooser = Intent.createChooser(fallbackIntent, "Pay with")
                    startActivity(chooser)
                    result.success(true)
                } else {
                    result.error("NO_UPI_APP", "No UPI app found on device", null)
                }
            } else {
                result.error("NO_UPI_APP", "No UPI app found on device", null)
            }
        } catch (e: Exception) {
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    private fun handleLaunchApp(packageName: String?, result: MethodChannel.Result) {
        if (packageName == null) {
            result.error("INVALID_ARGS", "Package name is required", null)
            return
        }
        try {
            val launchIntent = packageManager.getLaunchIntentForPackage(packageName)
            if (launchIntent != null) {
                startActivity(launchIntent)
                result.success(true)
            } else {
                result.error("APP_NOT_FOUND", "App not installed: $packageName", null)
            }
        } catch (e: Exception) {
            result.error("LAUNCH_FAILED", e.message, null)
        }
    }

    /**
     * Check if our app has notification listener permission.
     */
    private fun isNotificationAccessGranted(): Boolean {
        val flat = Settings.Secure.getString(contentResolver, "enabled_notification_listeners")
        if (!TextUtils.isEmpty(flat)) {
            val names = flat.split(":").toTypedArray()
            for (name in names) {
                val cn = ComponentName.unflattenFromString(name)
                if (cn != null && cn.packageName == packageName) {
                    return true
                }
            }
        }
        return false
    }

    /**
     * Open Android's notification access settings page.
     */
    private fun openNotificationAccessSettings() {
        val intent = Intent(Settings.ACTION_NOTIFICATION_LISTENER_SETTINGS)
        startActivity(intent)
    }

    private fun handleGetPendingNotifications(result: MethodChannel.Result) {
        try {
            val prefs = getSharedPreferences("cashiflow_notifications", Context.MODE_PRIVATE)
            val jsonStr = prefs.getString("pending_sms", "[]") ?: "[]"
            val jsonArray = JSONArray(jsonStr)
            
            val pendingList = mutableListOf<Map<String, String>>()
            for (i in 0 until jsonArray.length()) {
                val obj = jsonArray.getJSONObject(i)
                val map = mutableMapOf<String, String>()
                val keys = obj.keys()
                while (keys.hasNext()) {
                    val key = keys.next()
                    map[key] = obj.getString(key)
                }
                pendingList.add(map)
            }
            
            result.success(pendingList)
        } catch (e: Exception) {
            result.error("QUEUE_ERROR", "Failed to retrieve offline queue", e.message)
        }
    }

    private fun handleRemoveQueuedNotification(id: String?, result: MethodChannel.Result) {
        if (id == null) {
            result.error("INVALID_ARGS", "Message ID is required", null)
            return
        }
        try {
            val prefs = getSharedPreferences("cashiflow_notifications", Context.MODE_PRIVATE)
            val jsonStr = prefs.getString("pending_sms", "[]") ?: "[]"
            val oldArray = JSONArray(jsonStr)
            val newArray = JSONArray()
            
            var found = false
            for (i in 0 until oldArray.length()) {
                val obj = oldArray.getJSONObject(i)
                if (obj.optString("messageId") == id) {
                    found = true
                    continue 
                }
                newArray.put(obj)
            }
            
            if (found) {
                prefs.edit().putString("pending_sms", newArray.toString()).apply()
            }
            result.success(true)
        } catch (e: Exception) {
            result.error("QUEUE_ERROR", "Failed to clear queue item", e.message)
        }
    }
}
