package com.weberq.cashiflow

import android.content.Context
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject

/**
 * Which apps the user has let read the figures, and which have asked.
 *
 * Kept in shared preferences rather than in Hive on purpose. [FinanceProvider]
 * has to answer when the app is not running, and the whole point of the
 * provider is that it never opens a box. A grant also has to survive being read
 * from a binder thread while the app is shut, which prefs do and an isolate
 * does not.
 *
 * Android's own permission is checked before any of this — see the provider's
 * readPermission in the manifest — but an install-time permission is granted
 * once, to an app the user may have installed for an unrelated reason. This is
 * the gate the user actually holds: visible in Settings, revocable there, and
 * shut by default.
 */
object AccessStore {

    private const val TAG = "AccessStore"
    private const val PREFS = "cashiflow_access"
    private const val KEY_GRANTS = "grants"
    private const val KEY_REQUESTS = "requests"

    /**
     * How many unanswered requests are kept.
     *
     * An app refused in a loop must not be able to grow this file without
     * bound. Repeat asks from one package are counted in place, so the cap is
     * only ever reached by many different apps.
     */
    private const val MAX_REQUESTS = 50

    private fun prefs(context: Context) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)

    // ── What the provider asks ──

    /** Whether [packageName] may call [tool] right now. */
    @Synchronized
    fun allows(context: Context, packageName: String, tool: String): Boolean {
        val grant = grantFor(context, packageName) ?: return false
        if (grant.optString("state") != "allowed") return false
        val tools = grant.optJSONArray("tools") ?: return false
        for (i in 0 until tools.length()) {
            if (tools.optString(i) == tool) return true
        }
        return false
    }

    @Synchronized
    fun grantFor(context: Context, packageName: String): JSONObject? {
        val grants = grants(context)
        for (i in 0 until grants.length()) {
            val grant = grants.optJSONObject(i) ?: continue
            if (grant.optString("package") == packageName) return grant
        }
        return null
    }

    /** Records that a granted app read something, for the user to see later. */
    @Synchronized
    fun noteRead(context: Context, packageName: String) {
        val grants = grants(context)
        for (i in 0 until grants.length()) {
            val grant = grants.optJSONObject(i) ?: continue
            if (grant.optString("package") != packageName) continue
            grant.put("last_read_at", System.currentTimeMillis())
            grant.put("reads", grant.optInt("reads") + 1)
            write(context, KEY_GRANTS, grants)
            return
        }
    }

    /**
     * Records that an app asked for something it may not have.
     *
     * The call it came from has already failed. This exists so the user can
     * answer the question later from Settings instead of having to guess what
     * some app wanted, not so the read can be retried for it.
     */
    @Synchronized
    fun noteRequest(context: Context, packageName: String, label: String, tool: String) {
        // A refused app stays refused without being able to nag. Re-asking
        // after a No does not put the question back in front of the user.
        if (grantFor(context, packageName)?.optString("state") == "denied") return

        val requests = requests(context)
        for (i in 0 until requests.length()) {
            val request = requests.optJSONObject(i) ?: continue
            if (request.optString("package") == packageName &&
                request.optString("tool") == tool
            ) {
                request.put("asked_at", System.currentTimeMillis())
                request.put("attempts", request.optInt("attempts") + 1)
                request.put("label", label)
                write(context, KEY_REQUESTS, requests)
                return
            }
        }
        if (requests.length() >= MAX_REQUESTS) return
        requests.put(
            JSONObject()
                .put("package", packageName)
                .put("label", label)
                .put("tool", tool)
                .put("asked_at", System.currentTimeMillis())
                .put("attempts", 1)
        )
        write(context, KEY_REQUESTS, requests)
    }

    // ── What Settings asks ──

    @Synchronized
    fun grantsJson(context: Context): String = grants(context).toString()

    @Synchronized
    fun requestsJson(context: Context): String = requests(context).toString()

    /**
     * Writes the user's decision, and takes the matching questions off the list.
     *
     * [tools] is the whole of a Yes: an allowed app with an empty tool set reads
     * nothing, which is what taking away the last tool has to mean.
     */
    @Synchronized
    fun decide(
        context: Context,
        packageName: String,
        label: String,
        state: String,
        tools: List<String>,
    ) {
        val grants = grants(context)
        val kept = JSONArray()
        for (i in 0 until grants.length()) {
            val grant = grants.optJSONObject(i) ?: continue
            if (grant.optString("package") != packageName) kept.put(grant)
        }
        val existing = grantFor(context, packageName)
        kept.put(
            JSONObject()
                .put("package", packageName)
                .put("label", label)
                .put("state", state)
                .put("tools", JSONArray(tools))
                .put("decided_at", System.currentTimeMillis())
                // Carried across a change of mind, so narrowing a grant does not
                // quietly reset how much an app has already read.
                .put("last_read_at", existing?.opt("last_read_at"))
                .put("reads", existing?.optInt("reads") ?: 0)
        )
        write(context, KEY_GRANTS, kept)
        dropRequests(context, packageName)
    }

    /** Forgets an app entirely: no grant, no refusal, no pending question. */
    @Synchronized
    fun forget(context: Context, packageName: String) {
        val grants = grants(context)
        val kept = JSONArray()
        for (i in 0 until grants.length()) {
            val grant = grants.optJSONObject(i) ?: continue
            if (grant.optString("package") != packageName) kept.put(grant)
        }
        write(context, KEY_GRANTS, kept)
        dropRequests(context, packageName)
    }

    @Synchronized
    private fun dropRequests(context: Context, packageName: String) {
        val requests = requests(context)
        val kept = JSONArray()
        for (i in 0 until requests.length()) {
            val request = requests.optJSONObject(i) ?: continue
            if (request.optString("package") != packageName) kept.put(request)
        }
        write(context, KEY_REQUESTS, kept)
    }

    private fun grants(context: Context): JSONArray = read(context, KEY_GRANTS)

    private fun requests(context: Context): JSONArray = read(context, KEY_REQUESTS)

    private fun read(context: Context, key: String): JSONArray = try {
        JSONArray(prefs(context).getString(key, "[]") ?: "[]")
    } catch (e: Exception) {
        Log.e(TAG, "Could not read $key; starting it over", e)
        JSONArray()
    }

    private fun write(context: Context, key: String, value: JSONArray) {
        prefs(context).edit().putString(key, value.toString()).apply()
    }
}
