package com.weberq.cashiflow

import android.content.Context
import android.net.Uri
import android.util.Log
import androidx.documentfile.provider.DocumentFile
import androidx.work.Constraints
import androidx.work.ExistingPeriodicWorkPolicy
import androidx.work.PeriodicWorkRequestBuilder
import androidx.work.WorkManager
import androidx.work.Worker
import androidx.work.WorkerParameters
import java.io.File
import java.text.SimpleDateFormat
import java.util.Calendar
import java.util.Date
import java.util.Locale
import java.util.concurrent.TimeUnit

/**
 * A copy of the user's data, taken once a day while the phone is idle.
 *
 * Deliberately a file copy done in Kotlin rather than an export written by Dart.
 * The Hive boxes are the data; copying them captures everything exactly, needs
 * no schema knowledge, and — the reason that settles it — never opens Hive. A
 * Dart backup would have to open the boxes from a background isolate, and two
 * isolates holding the same box fight over its lock file.
 *
 * Boxes are append-only, so a copy taken mid-write can at worst end with a torn
 * final frame, which the reader skips. There is no state in which a copy is
 * unusable.
 */
class DailyBackupWorker(context: Context, params: WorkerParameters) :
    Worker(context, params) {

    override fun doWork(): Result {
        return if (DailyBackup.run(applicationContext)) Result.success() else Result.retry()
    }
}

object DailyBackup {

    private const val TAG = "DailyBackup"
    private const val WORK_NAME = "cashiflow-daily-backup"

    /** The hour the copy is taken, local time. Chosen to be asleep for most people. */
    private const val BACKUP_HOUR = 2

    /** How many days of copies to keep before the oldest is dropped. */
    private const val KEEP = 7

    /** Every box main.dart opens; test/daily_backup_boxes_test.dart holds the two together. */
    private val BOXES = listOf(
        "transactions_v2.hive", "accounts.hive", "categories.hive", "user_settings.hive",
        "loans.hive", "chat_messages.hive",
    )

    /**
     * The readable summary, carried out with the copy.
     *
     * The boxes are the backup; nothing but this app can read them. This file
     * is the other half: the same figures, masked, as JSON, so that whatever
     * syncs the chosen folder — a Drive sync app, a card, anything — leaves a
     * current summary somewhere an assistant can actually open.
     *
     * Written by the app, not here. See lib/data/services/ai_gateway_service.dart;
     * this only carries it.
     */
    private const val SUMMARY_SOURCE = "ai_gateway/summary.json"
    private const val SUMMARY_NAME = "cashi-flow-summary.json"

    private const val PREFS = NotificationQueue.PREFS
    private const val KEY_LAST_BACKUP = "last_backup_at"

    /** Tree the user chose for copies that must outlive an uninstall. */
    private const val KEY_FOLDER_URI = "backup_folder_uri"

    /**
     * Where copies live: the app's own folder on external storage, so the user
     * can reach them with a file manager or over USB without the app doing
     * anything, and without asking for a storage permission.
     *
     * This does not survive an uninstall. The manual export in Settings writes
     * wherever the user chooses and is the one to use before wiping a phone.
     */
    fun backupRoot(context: Context): File =
        File(context.getExternalFilesDir(null) ?: context.filesDir, "backups")

    /** Schedules the daily copy, aligned to the next [BACKUP_HOUR]. */
    fun schedule(context: Context) {
        val request = PeriodicWorkRequestBuilder<DailyBackupWorker>(1, TimeUnit.DAYS)
            .setInitialDelay(millisUntilNextRun(), TimeUnit.MILLISECONDS)
            .setConstraints(
                Constraints.Builder()
                    // Not while the battery is nearly flat, and not while the
                    // phone is in someone's hand — this is housekeeping.
                    .setRequiresBatteryNotLow(true)
                    .setRequiresDeviceIdle(true)
                    .build()
            )
            .build()

        WorkManager.getInstance(context).enqueueUniquePeriodicWork(
            WORK_NAME,
            // KEEP, not UPDATE: re-scheduling on every launch would reset the
            // delay and a phone opened daily would never reach the hour.
            ExistingPeriodicWorkPolicy.KEEP,
            request,
        )
    }

    private fun millisUntilNextRun(): Long {
        val now = Calendar.getInstance()
        val next = (now.clone() as Calendar).apply {
            set(Calendar.HOUR_OF_DAY, BACKUP_HOUR)
            set(Calendar.MINUTE, 0)
            set(Calendar.SECOND, 0)
            set(Calendar.MILLISECOND, 0)
            if (!after(now)) add(Calendar.DAY_OF_YEAR, 1)
        }
        return next.timeInMillis - now.timeInMillis
    }

    /** The folder the user picked, or null when they have not picked one. */
    fun chosenFolder(context: Context): Uri? =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getString(KEY_FOLDER_URI, null)?.let(Uri::parse)

    fun setChosenFolder(context: Context, uri: Uri?) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
            .apply { if (uri == null) remove(KEY_FOLDER_URI) else putString(KEY_FOLDER_URI, uri.toString()) }
            .apply()
    }

    /** A readable name for the chosen folder, for Settings to show. */
    fun chosenFolderName(context: Context): String? {
        val uri = chosenFolder(context) ?: return null
        return try {
            val rawName = DocumentFile.fromTreeUri(context, uri)?.name ?: uri.lastPathSegment
            if (rawName == null) return null
            val trimmed = rawName.trim()
            if (trimmed.equals("Cashi flow", ignoreCase = true) || trimmed.equals("CashiFlow", ignoreCase = true)) {
                trimmed
            } else {
                "$trimmed/Cashi flow"
            }
        } catch (_: Exception) {
            uri.lastPathSegment
        }
    }

    /**
     * Whether the folder the user picked can still be written to.
     *
     * Null when they never picked one. Otherwise this is a real question, not
     * a formality: the grant that comes with picking a folder is held by the
     * system, not by this app, and it can go away on its own — an uninstall,
     * storage being cleared, or the system dropping it. The stored URI outlives
     * the grant, so "a folder is set" and "that folder can be written to" are
     * two different facts and the app knew only the first. It then told the
     * user their copies were going somewhere they were not.
     *
     * Asks without creating anything, for the same reason [status] does.
     */
    fun chosenFolderWritable(context: Context): Boolean? {
        val uri = chosenFolder(context) ?: return null
        return try {
            DocumentFile.fromTreeUri(context, uri)?.canWrite() == true
        } catch (_: Exception) {
            // A revoked grant surfaces as a SecurityException from the
            // provider, which is an answer: no.
            false
        }
    }

    /**
     * Finds or creates a dedicated "Cashi flow" subfolder if the user picked a parent folder (e.g. Download).
     */
    private fun getTargetFolder(tree: DocumentFile): DocumentFile {
        val name = tree.name?.trim() ?: ""
        if (name.equals("Cashi flow", ignoreCase = true) || name.equals("CashiFlow", ignoreCase = true)) {
            return tree
        }
        val existing = tree.findFile("Cashi flow")
        if (existing != null && existing.isDirectory) {
            return existing
        }
        return tree.createDirectory("Cashi flow") ?: tree
    }

    /**
     * Mirrors today's copy into the user's folder.
     *
     * Best-effort on purpose: the folder can be on a card that has been removed,
     * or in a cloud provider that is offline, and none of that should fail the
     * backup that already succeeded on the phone.
     */
    private fun mirrorToChosenFolder(context: Context, from: File, day: String) {
        val treeUri = chosenFolder(context) ?: return
        try {
            val tree = DocumentFile.fromTreeUri(context, treeUri) ?: return
            if (!tree.canWrite()) {
                Log.w(TAG, "Chosen backup folder is no longer writable.")
                return
            }
            val targetFolder = getTargetFolder(tree)
            // One folder per day, replacing any half-written earlier attempt.
            targetFolder.findFile(day)?.delete()
            val dayDir = targetFolder.createDirectory(day) ?: return
            for (file in from.listFiles() ?: emptyArray()) {
                val target = dayDir.createFile(mimeFor(file.name), file.name) ?: continue
                context.contentResolver.openOutputStream(target.uri)?.use { out ->
                    file.inputStream().use { it.copyTo(out) }
                }
            }
            pruneChosenFolder(targetFolder)
            writeLatestSummary(context, targetFolder, from)
            Log.d(TAG, "Mirrored $day into the chosen folder.")
        } catch (e: Exception) {
            Log.w(TAG, "Could not mirror into the chosen folder", e)
        }
    }

    /** Puts the app's latest summary next to today's boxes. */
    private fun copySummaryInto(context: Context, dayDir: File) {
        val summary = File(context.filesDir, SUMMARY_SOURCE)
        if (!summary.isFile) {
            Log.d(TAG, "No summary written yet; copying the boxes only.")
            return
        }
        try {
            summary.copyTo(File(dayDir, SUMMARY_NAME), overwrite = true)
        } catch (e: Exception) {
            // The boxes are the backup. A missing summary is a smaller problem
            // than a backup reported as failed.
            Log.w(TAG, "Could not carry the summary along", e)
        }
    }

    /**
     * Keeps one summary at a fixed name at the top of the chosen folder.
     *
     * The dated folders are for restoring. This is for reading: an assistant
     * pointed at a file inside `2026-12-29/` would need re-pointing tomorrow, so
     * the newest summary is also written once, here, under a name that does not
     * change. Overwritten each night rather than added to.
     */
    private fun writeLatestSummary(context: Context, tree: DocumentFile, dayDir: File) {
        val summary = File(dayDir, SUMMARY_NAME)
        if (!summary.isFile) return
        try {
            tree.findFile(SUMMARY_NAME)?.delete()
            val target = tree.createFile("application/json", SUMMARY_NAME) ?: return
            context.contentResolver.openOutputStream(target.uri)?.use { out ->
                summary.inputStream().use { it.copyTo(out) }
            }
            Log.d(TAG, "Left a current summary at the top of the chosen folder.")
        } catch (e: Exception) {
            Log.w(TAG, "Could not leave the latest summary", e)
        }
    }

    /**
     * A folder sync shows a file by what it claims to be. The boxes are opaque,
     * but the summary is JSON and saying so is the difference between something
     * an assistant will open and something it will skip.
     */
    private fun mimeFor(name: String): String =
        if (name.endsWith(".json")) "application/json" else "application/octet-stream"

    private fun pruneChosenFolder(tree: DocumentFile) {
        tree.listFiles()
            .filter { it.isDirectory && it.name != null }
            .sortedByDescending { it.name }
            .drop(KEEP)
            .forEach { it.delete() }
    }

    /** Takes a copy now. Returns false only when nothing could be copied. */
    /**
     * Where Hive keeps its boxes.
     *
     * Flutter's getApplicationDocumentsDirectory() is `<data>/app_flutter`, a
     * sibling of `filesDir` (`<data>/files`) rather than a child of it. Reading
     * it as `filesDir/app_flutter` finds nothing and backs up an empty folder,
     * which is worse than failing outright.
     */
    private fun hiveDir(context: Context): File =
        File(context.filesDir.parentFile, "app_flutter")

    @Synchronized
    fun run(context: Context): Boolean {
        val source = hiveDir(context)
        if (!source.isDirectory) {
            Log.w(TAG, "No data directory at ${source.absolutePath}; nothing to copy.")
            return true
        }

        val stamp = SimpleDateFormat("yyyy-MM-dd", Locale.US).format(Date())
        val target = File(backupRoot(context), stamp)
        return try {
            // mkdirs() reports failure by returning false, and the copy that
            // follows then fails one file at a time with EACCES. Worth catching
            // here and saying why: if this folder was ever created over adb it
            // belongs to `shell`, the app cannot make a day folder inside it,
            // and the backup fails every night without anything saying so.
            if (!target.isDirectory && !target.mkdirs()) {
                Log.e(
                    TAG,
                    "Could not create ${target.absolutePath}. If this folder was " +
                        "made over adb it is not owned by the app. Delete " +
                        "${backupRoot(context).absolutePath} and it will be " +
                        "rebuilt on the next run.",
                )
                return false
            }
            var copied = 0
            for (name in BOXES) {
                val box = File(source, name)
                if (!box.isFile) continue
                box.copyTo(File(target, name), overwrite = true)
                copied++
            }
            if (copied == 0) {
                target.delete()
                Log.w(TAG, "No boxes found to copy.")
                return true
            }
            copySummaryInto(context, target)
            prune(context)
            mirrorToChosenFolder(context, target, stamp)
            context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
                .edit().putLong(KEY_LAST_BACKUP, System.currentTimeMillis()).apply()
            Log.d(TAG, "Backed up $copied box(es) to ${target.absolutePath}")
            true
        } catch (e: Exception) {
            Log.e(TAG, "Backup failed", e)
            // Leave a half-written folder behind rather than a plausible-looking
            // one that is missing boxes.
            target.deleteRecursively()
            false
        }
    }

    /** Drops all but the newest [KEEP] copies. */
    private fun prune(context: Context) {
        val days = backupRoot(context).listFiles { f -> f.isDirectory } ?: return
        days.sortedByDescending { it.name }
            .drop(KEEP)
            .forEach { it.deleteRecursively() }
    }

    /** What Settings shows: when the last copy was taken, and what is on disk. */
    fun status(context: Context): Map<String, Any> {
        val last = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE)
            .getLong(KEY_LAST_BACKUP, 0L)
        val days = (backupRoot(context).listFiles { f -> f.isDirectory } ?: emptyArray())
            .map { it.name }
            .sortedDescending()
        return mapOf(
            // False means the next copy will fail. Surfaced so a backup that
            // has quietly not run for weeks can be seen rather than assumed.
            //
            // Asks without creating anything. Reporting status is a read, and
            // an earlier version of this line called mkdirs(): it repaired the
            // folder as a side effect of being looked at, which also meant it
            // could never report the fault it was added to reveal.
            "canWrite" to backupRoot(context).let { root ->
                if (root.isDirectory) root.canWrite() else root.parentFile?.canWrite() == true
            },
            "lastBackupAt" to last,
            "days" to days,
            "location" to backupRoot(context).absolutePath,
            "folderName" to (chosenFolderName(context) ?: ""),
            // Absent when no folder is chosen; false when one is chosen but the
            // app can no longer write there, which is the case Settings used to
            // report as a working folder.
            "folderWritable" to (chosenFolderWritable(context) ?: false),
            "folderChosen" to (chosenFolder(context) != null),
        )
    }

    /**
     * Puts a copy back. The caller must have closed Hive first — the app
     * restarts itself afterwards, which is the simplest way to guarantee it.
     */
    @Synchronized
    fun restore(context: Context, day: String): Boolean {
        val from = File(backupRoot(context), day)
        if (!from.isDirectory) return false
        val into = hiveDir(context)
        return try {
            for (name in BOXES) {
                val box = File(from, name)
                if (!box.isFile) continue
                box.copyTo(File(into, name), overwrite = true)
                // A stale lock file beside a replaced box confuses Hive on open.
                File(into, name.replace(".hive", ".lock")).delete()
            }
            true
        } catch (e: Exception) {
            Log.e(TAG, "Restore failed", e)
            false
        }
    }
}
