package com.weberq.cashiflow

import android.content.ContentProvider
import android.content.ContentValues
import android.content.Context
import android.content.UriMatcher
import android.database.Cursor
import android.database.MatrixCursor
import android.net.Uri
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.io.File

/**
 * Lets another app on this phone read the figures, once the user has said it may.
 *
 * Read-only, and not as a matter of policy: insert, update and delete throw, and
 * there is no code path here that opens a box. What it serves is a file the app
 * wrote while it was last open (see lib/domain/ai_gateway.dart). That split is
 * the same one the daily backup makes, for the same reason — Hive already has a
 * writer in the Dart isolate, and a second reader holding the lock file is how a
 * ledger gets corrupted.
 *
 * The consequence is that an answer is as fresh as the last time the app ran, so
 * every answer carries `as_of` and `age_seconds`. A caller that cares can check;
 * a caller that does not cannot be misled about what it was told.
 *
 * Nothing here reaches the network. The app holds no INTERNET permission, and
 * this provider does not change that: it is a door between two apps on one
 * phone, and it opens only inwards.
 */
class FinanceProvider : ContentProvider() {

    companion object {
        private const val TAG = "FinanceProvider"

        const val AUTHORITY = "com.weberq.cashiflow.finances"

        /** What the app leaves for us, relative to filesDir. */
        const val ANSWERS_FILE = "ai_gateway/answers.json"

        private const val TOOLS = 1
        private const val BALANCES = 2
        private const val MONTHLY = 3
        private const val EMIS = 4
        private const val DUES = 5
        private const val TRANSACTIONS = 6
        private const val STATUS = 7

        /**
         * The path each query is reached at, and the tool it is a grant for.
         *
         * `tools` and `status` carry no figures — a catalogue and a timestamp —
         * so they answer without a grant. That is deliberate: an app has to be
         * able to find out what it could ask for, and whether the data is stale,
         * before the user has decided anything. Everything with a number in it
         * is behind [AccessStore].
         */
        private val TOOL_FOR = mapOf(
            BALANCES to "get_account_balances",
            MONTHLY to "get_monthly_expenses",
            EMIS to "get_upcoming_emis",
            DUES to "get_credit_card_dues",
            TRANSACTIONS to "search_transactions",
        )

        private val COLUMNS = arrayOf(
            "tool", "as_of", "generated_at", "age_seconds", "currency",
            "schema_version", "json",
        )

        private val matcher = UriMatcher(UriMatcher.NO_MATCH).apply {
            addURI(AUTHORITY, "tools", TOOLS)
            addURI(AUTHORITY, "status", STATUS)
            addURI(AUTHORITY, "account_balances", BALANCES)
            addURI(AUTHORITY, "monthly_expenses", MONTHLY)
            addURI(AUTHORITY, "upcoming_emis", EMIS)
            addURI(AUTHORITY, "credit_card_dues", DUES)
            addURI(AUTHORITY, "transactions", TRANSACTIONS)
        }

        fun answersFile(context: Context): File = File(context.filesDir, ANSWERS_FILE)
    }

    override fun onCreate(): Boolean = true

    override fun getType(uri: Uri): String =
        if (matcher.match(uri) == UriMatcher.NO_MATCH) {
            throw IllegalArgumentException("Cashi Flow has nothing at $uri.")
        } else {
            "vnd.android.cursor.item/vnd.$AUTHORITY.answer"
        }

    override fun query(
        uri: Uri,
        projection: Array<out String>?,
        selection: String?,
        selectionArgs: Array<out String>?,
        sortOrder: String?,
    ): Cursor? {
        val context = context ?: return null
        val match = matcher.match(uri)
        if (match == UriMatcher.NO_MATCH) {
            throw IllegalArgumentException("Cashi Flow has nothing at $uri.")
        }

        // Android tells us who is on the other end; an app cannot claim to be
        // another one. Everything downstream trusts this and only this.
        val caller = callingPackage
        if (caller.isNullOrEmpty()) {
            throw SecurityException("Cashi Flow could not tell which app was asking.")
        }

        val tool = TOOL_FOR[match]
        if (tool != null && caller != context.packageName) {
            if (!AccessStore.allows(context, caller, tool)) {
                // Recorded so the user can answer it from Settings. The call
                // still fails now: nothing is held back to be served later.
                AccessStore.noteRequest(context, caller, labelOf(context, caller), tool)
                throw SecurityException(
                    "Cashi Flow has not been given permission for $caller to read $tool. " +
                        "Open Cashi Flow, then Settings, then App access to decide."
                )
            }
        }

        val answers = readAnswers(context)
            ?: throw IllegalStateException(
                "Cashi Flow has not written its figures yet. Open the app once."
            )

        val body: JSONObject = when (match) {
            TOOLS -> JSONObject().put("tools", answers.optJSONArray("tools") ?: JSONArray())
            STATUS -> status(context, answers, caller)
            BALANCES, DUES -> answerFor(answers, tool!!)
            MONTHLY -> monthly(answers, uri)
            EMIS -> emis(answers, uri)
            TRANSACTIONS -> transactions(answers, uri)
            else -> throw IllegalArgumentException("Cashi Flow has nothing at $uri.")
        }

        if (tool != null && caller != context.packageName) {
            AccessStore.noteRead(context, caller)
        }

        return cursorOf(tool ?: uri.lastPathSegment ?: "status", answers, body)
    }

    /** What an app may ask for, how stale the figures are, and where it stands. */
    private fun status(context: Context, answers: JSONObject, caller: String): JSONObject {
        val grant = AccessStore.grantFor(context, caller)
        val granted = JSONArray()
        grant?.optJSONArray("tools")?.let { tools ->
            for (i in 0 until tools.length()) granted.put(tools.optString(i))
        }
        return JSONObject()
            .put("package", caller)
            .put("state", grant?.optString("state") ?: "pending")
            .put("granted_tools", granted)
            .put("months_held", answers.optJSONArray("months_held") ?: JSONArray())
            .put("emi_horizons", answers.optJSONArray("emi_horizons") ?: JSONArray())
    }

    private fun answerFor(answers: JSONObject, tool: String): JSONObject =
        answers.optJSONObject("answers")?.optJSONObject(tool)
            ?: throw IllegalStateException("Cashi Flow holds no answer for $tool.")

    /** One month of spending, by `month=2026-12`. Defaults to the newest held. */
    private fun monthly(answers: JSONObject, uri: Uri): JSONObject {
        val held = answerFor(answers, "get_monthly_expenses")
        val asked = uri.getQueryParameter("month")
        if (asked.isNullOrEmpty()) {
            val newest = answers.optJSONArray("months_held")?.optString(0)
            return held.optJSONObject(newest ?: "")
                ?: throw IllegalStateException("Cashi Flow holds no months yet.")
        }
        return held.optJSONObject(asked) ?: throw IllegalArgumentException(
            "Cashi Flow holds $asked for no month. It holds: " +
                "${answers.optJSONArray("months_held")}."
        )
    }

    /**
     * What is due, by `within_days`.
     *
     * Each horizon is a whole answer worked out in advance, so a request that
     * falls between two is served the wider one. The answer says which, and it
     * always rounds outwards — an answer that left out something due would be
     * worse than one that mentions something far off.
     */
    private fun emis(answers: JSONObject, uri: Uri): JSONObject {
        val held = answerFor(answers, "get_upcoming_emis")
        val asked = uri.getQueryParameter("within_days")?.toIntOrNull() ?: 30
        val horizons = answers.optJSONArray("emi_horizons") ?: JSONArray()
        var chosen = -1
        for (i in 0 until horizons.length()) {
            val horizon = horizons.optInt(i)
            if (asked <= horizon) { chosen = horizon; break }
        }
        if (chosen < 0 && horizons.length() > 0) chosen = horizons.optInt(horizons.length() - 1)
        return held.optJSONObject("$chosen")
            ?: throw IllegalStateException("Cashi Flow holds no horizon for $asked days.")
    }

    /**
     * The transactions the app left for us, narrowed.
     *
     * Only filters that are exact on a row are offered: a date range, an
     * account at either end of a transfer, a category, a type. Nothing here
     * decides what counts as spending or whether a row is visible — the app
     * settled both before writing the file.
     */
    private fun transactions(answers: JSONObject, uri: Uri): JSONObject {
        val source = answerFor(answers, "search_transactions")
        val rows = source.optJSONArray("transactions") ?: JSONArray()

        val from = uri.getQueryParameter("from")
        val to = uri.getQueryParameter("to")
        val accountId = uri.getQueryParameter("account_id")
        val categoryId = uri.getQueryParameter("category_id")
        val type = uri.getQueryParameter("type")
        val limit = (uri.getQueryParameter("limit")?.toIntOrNull() ?: 100).coerceIn(1, 500)
        val offset = (uri.getQueryParameter("offset")?.toIntOrNull() ?: 0).coerceAtLeast(0)

        val matched = JSONArray()
        for (i in 0 until rows.length()) {
            val row = rows.optJSONObject(i) ?: continue
            val date = row.optString("date")
            if (from != null && date < from) continue
            // Exclusive, so a caller can ask month by month without overlap.
            if (to != null && date >= to) continue
            if (categoryId != null && row.optString("category_id") != categoryId) continue
            if (type != null && row.optString("type") != type) continue
            if (accountId != null &&
                row.optString("account_id") != accountId &&
                row.optString("to_account_id") != accountId
            ) continue
            matched.put(row)
        }

        val page = JSONArray()
        var taken = 0
        var index = offset
        while (index < matched.length() && taken < limit) {
            page.put(matched.get(index))
            index++
            taken++
        }

        return JSONObject()
            .put("query", "search_transactions")
            .put("filters", JSONObject()
                .put("from", from).put("to_exclusive", to)
                .put("account_id", accountId).put("category_id", categoryId)
                .put("type", type))
            .put("total_matching", matched.length())
            .put("offset", offset)
            .put("returned", page.length())
            .put("limit", limit)
            .put("has_more", offset + page.length() < matched.length())
            // The app wrote only its most recent page. Said plainly, because a
            // caller reaching past the oldest row held would otherwise read a
            // short answer as a complete one.
            .put("rows_held", source.optInt("rows_held"))
            .put("source_total", source.optInt("source_total"))
            .put("truncated", source.optBoolean("truncated"))
            .put("transactions", page)
    }

    private fun cursorOf(tool: String, answers: JSONObject, body: JSONObject): Cursor {
        val asOf = answers.optString("as_of")
        val cursor = MatrixCursor(COLUMNS, 1)
        cursor.addRow(
            arrayOf(
                tool,
                asOf,
                answers.optString("generated_at"),
                ageSeconds(answers.optString("generated_at")),
                answers.optString("currency"),
                answers.optInt("schema_version"),
                body.toString(),
            )
        )
        return cursor
    }

    /** How old the figures are, or -1 when the stamp cannot be read. */
    private fun ageSeconds(generatedAt: String?): Long {
        if (generatedAt.isNullOrEmpty()) return -1
        return try {
            val written = java.time.Instant.parse(
                if (generatedAt.endsWith("Z")) generatedAt else generatedAt + "Z"
            ).toEpochMilli()
            ((System.currentTimeMillis() - written) / 1000).coerceAtLeast(0)
        } catch (e: Exception) {
            -1
        }
    }

    private fun readAnswers(context: Context): JSONObject? {
        val file = answersFile(context)
        if (!file.isFile) return null
        return try {
            JSONObject(file.readText())
        } catch (e: Exception) {
            Log.e(TAG, "The figures on disk could not be read", e)
            null
        }
    }

    /** The asking app's own name, for the user to recognise in Settings. */
    private fun labelOf(context: Context, packageName: String): String = try {
        val pm = context.packageManager
        pm.getApplicationLabel(pm.getApplicationInfo(packageName, 0)).toString()
    } catch (e: Exception) {
        packageName
    }

    // ── Read-only, and not by convention ──
    //
    // There is no write path to disable. These exist because ContentProvider
    // declares them, and throwing is the honest implementation.

    override fun insert(uri: Uri, values: ContentValues?): Uri? =
        throw UnsupportedOperationException("Cashi Flow's figures are read-only.")

    override fun update(
        uri: Uri,
        values: ContentValues?,
        selection: String?,
        selectionArgs: Array<out String>?,
    ): Int = throw UnsupportedOperationException("Cashi Flow's figures are read-only.")

    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException("Cashi Flow's figures are read-only.")
}
