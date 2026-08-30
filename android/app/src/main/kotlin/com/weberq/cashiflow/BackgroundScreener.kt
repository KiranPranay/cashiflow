package com.weberq.cashiflow

import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.flutter.FlutterInjector
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.dart.DartExecutor
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.FlutterCallbackInformation
import org.json.JSONArray

/**
 * Runs the Dart screening code while the app is closed.
 *
 * The notification listener keeps working when the app is not running — Android
 * restarts the process to rebind it — but nothing Dart-side used to run until
 * the user opened the app, so captured payments sat in the queue unscreened.
 *
 * This starts a headless Flutter engine on a background Dart entrypoint and asks
 * it to screen whatever is queued. That isolate deliberately never touches Hive:
 * two isolates opening the same box fight over its lock file. It only annotates
 * the queue with what it worked out, so opening the app is then just a fast
 * write of already-screened items.
 */
object BackgroundScreener {

    private const val TAG = "BgScreener"
    const val CHANNEL = "com.weberq.cashiflow/background"

    /** Coalesces a burst of notifications into one screening run. */
    private const val DEBOUNCE_MS = 2500L

    /** Tear the engine down once it has been idle this long. */
    private const val IDLE_SHUTDOWN_MS = 90_000L

    private val main = Handler(Looper.getMainLooper())

    private var engine: FlutterEngine? = null
    private var channel: MethodChannel? = null

    /** True once the Dart side has reported it is listening. */
    private var ready = false

    /** A screening run was asked for before Dart was ready. */
    private var runWhenReady = false

    private val runSoon = Runnable { startAndScreen() }
    private val shutdownWhenIdle = Runnable { shutdown() }

    private lateinit var appContext: Context

    /** Remembers the Dart entrypoint so it can be launched with no Activity. */
    fun saveEntrypoint(context: Context, handle: Long) {
        context.getSharedPreferences(NotificationQueue.PREFS, Context.MODE_PRIVATE)
            .edit().putLong(NotificationQueue.KEY_ENTRYPOINT, handle).apply()
        Log.d(TAG, "Background entrypoint registered.")
    }

    /**
     * Asks for a screening run. Safe to call for every notification: calls are
     * coalesced, and skipped entirely while the app is in the foreground, where
     * the UI isolate is already draining the queue.
     */
    fun requestScreening(context: Context) {
        appContext = context.applicationContext
        if (NotificationQueue.isAppInForeground(appContext)) {
            Log.d(TAG, "App is open; leaving the queue to the UI isolate.")
            return
        }
        main.removeCallbacks(runSoon)
        main.postDelayed(runSoon, DEBOUNCE_MS)
    }

    private fun startAndScreen() {
        if (NotificationQueue.isAppInForeground(appContext)) return
        if (NotificationQueue.pendingCount(appContext) == 0) return

        main.removeCallbacks(shutdownWhenIdle)
        if (ready) {
            screen()
            return
        }
        runWhenReady = true
        startEngine()
    }

    private fun startEngine() {
        if (engine != null) return

        val handle = appContext
            .getSharedPreferences(NotificationQueue.PREFS, Context.MODE_PRIVATE)
            .getLong(NotificationQueue.KEY_ENTRYPOINT, 0L)
        if (handle == 0L) {
            Log.w(TAG, "No background entrypoint yet; the app has to run once first.")
            return
        }

        try {
            // The loader has to come first: looking up a Dart callback calls
            // into libflutter, which is not loaded until initialisation
            // completes. Doing it the other way round throws
            // UnsatisfiedLinkError and takes the whole process down.
            val loader = FlutterInjector.instance().flutterLoader()
            if (!loader.initialized()) loader.startInitialization(appContext)
            loader.ensureInitializationComplete(appContext, null)

            val callback = FlutterCallbackInformation.lookupCallbackInformation(handle)
            if (callback == null) {
                Log.w(TAG, "Stored entrypoint no longer resolves; clearing it.")
                appContext.getSharedPreferences(NotificationQueue.PREFS, Context.MODE_PRIVATE)
                    .edit().remove(NotificationQueue.KEY_ENTRYPOINT).apply()
                return
            }

            val created = FlutterEngine(appContext)
            channel = MethodChannel(created.dartExecutor.binaryMessenger, CHANNEL).also {
                it.setMethodCallHandler(::handleCall)
            }
            // Screening with the app closed still needs a model to think with.
            LocalAiBridge.register(appContext, created.dartExecutor.binaryMessenger)
            created.dartExecutor.executeDartCallback(
                DartExecutor.DartCallback(appContext.assets, loader.findAppBundlePath(), callback)
            )
            engine = created
            Log.d(TAG, "Headless engine started.")
        } catch (e: Throwable) {
            // Background screening is an optimisation: if it cannot start, the
            // queue is still on disk and the app drains it on next launch.
            // Never let that failure kill the notification listener's process.
            Log.e(TAG, "Could not start the headless engine", e)
            shutdown()
        }
    }

    private fun handleCall(call: io.flutter.plugin.common.MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "backgroundReady" -> {
                ready = true
                result.success(true)
                if (runWhenReady) {
                    runWhenReady = false
                    screen()
                }
            }
            "getQueue" -> result.success(NotificationQueue.read(appContext))
            "getContext" -> result.success(NotificationQueue.readScreeningContext(appContext))
            "updateQueueItem" -> {
                val id = call.argument<String>("id")
                val fields = call.argument<Map<String, String>>("fields")
                if (id == null || fields == null) {
                    result.error("INVALID_ARGS", "id and fields are required", null)
                } else {
                    NotificationQueue.update(appContext, id, fields)
                    result.success(true)
                }
            }
            "removeQueueItem" -> {
                val id = call.argument<String>("id")
                if (id == null) {
                    result.error("INVALID_ARGS", "id is required", null)
                } else {
                    NotificationQueue.remove(appContext, id)
                    result.success(true)
                }
            }
            "screeningFinished" -> {
                result.success(true)
                // Hold the engine briefly in case more notifications land.
                main.removeCallbacks(shutdownWhenIdle)
                main.postDelayed(shutdownWhenIdle, IDLE_SHUTDOWN_MS)
            }
            else -> result.notImplemented()
        }
    }

    private fun screen() {
        val ch = channel ?: return
        Log.d(TAG, "Screening ${NotificationQueue.pendingCount(appContext)} queued item(s) in the background.")
        ch.invokeMethod("screenQueue", null)
    }

    /** Frees the headless engine. The queue is on disk, so nothing is lost. */
    fun shutdown() {
        main.removeCallbacks(runSoon)
        main.removeCallbacks(shutdownWhenIdle)
        try {
            engine?.destroy()
        } catch (_: Exception) {
        }
        engine = null
        channel = null
        ready = false
        runWhenReady = false
        LocalAiBridge.release()
        Log.d(TAG, "Headless engine stopped.")
    }
}

/**
 * The on-disk queue of captured notifications, shared by the listener, the
 * headless screening isolate and the app.
 */
object NotificationQueue {
    const val PREFS = "cashiflow_notifications"
    const val KEY_QUEUE = "pending_sms"
    const val KEY_ENTRYPOINT = "background_entrypoint_handle"
    const val KEY_FOREGROUND = "app_in_foreground"
    const val KEY_CONTEXT = "screening_context"

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    /**
     * Whether the app's UI is on screen right now.
     *
     * Deliberately held in memory, not in shared preferences: the listener and
     * the Activity share a process, so a force-stop or a crash resets this to
     * false on its own. A persisted flag would stay stuck at true and the
     * background screener would stand down forever.
     */
    @Volatile
    private var activityResumed = false

    fun isAppInForeground(@Suppress("UNUSED_PARAMETER") context: Context): Boolean =
        activityResumed

    fun setAppInForeground(context: Context, value: Boolean) {
        activityResumed = value
        // Mirrored only so the value can be inspected while debugging.
        prefs(context).edit().putBoolean(KEY_FOREGROUND, value).apply()
    }

    fun readScreeningContext(context: Context): String =
        prefs(context).getString(KEY_CONTEXT, "{}") ?: "{}"

    fun writeScreeningContext(context: Context, json: String) {
        prefs(context).edit().putString(KEY_CONTEXT, json).apply()
    }

    fun rawQueue(context: Context): JSONArray =
        try {
            JSONArray(prefs(context).getString(KEY_QUEUE, "[]") ?: "[]")
        } catch (_: Exception) {
            JSONArray()
        }

    fun pendingCount(context: Context): Int = rawQueue(context).length()

    /** The queue as a list of plain string maps, ready for a MethodChannel. */
    fun read(context: Context): List<Map<String, String>> {
        val array = rawQueue(context)
        val out = mutableListOf<Map<String, String>>()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            val map = mutableMapOf<String, String>()
            val keys = obj.keys()
            while (keys.hasNext()) {
                val key = keys.next()
                map[key] = obj.optString(key)
            }
            out.add(map)
        }
        return out
    }

    /** Merges [fields] into the queued item with this messageId. */
    @Synchronized
    fun update(context: Context, messageId: String, fields: Map<String, String>) {
        val array = rawQueue(context)
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            if (obj.optString("messageId") != messageId) continue
            fields.forEach { (k, v) -> obj.put(k, v) }
            array.put(i, obj)
            prefs(context).edit().putString(KEY_QUEUE, array.toString()).apply()
            return
        }
    }

    @Synchronized
    fun remove(context: Context, messageId: String) {
        val array = rawQueue(context)
        val kept = JSONArray()
        for (i in 0 until array.length()) {
            val obj = array.optJSONObject(i) ?: continue
            if (obj.optString("messageId") == messageId) continue
            kept.put(obj)
        }
        prefs(context).edit().putString(KEY_QUEUE, kept.toString()).apply()
    }
}
