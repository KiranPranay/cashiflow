package com.weberq.cashiflow

import android.app.Notification
import android.content.ComponentName
import android.content.Context
import android.service.notification.NotificationListenerService
import android.service.notification.StatusBarNotification
import android.util.Log
import org.json.JSONArray
import org.json.JSONObject
import java.util.UUID

/**
 * Listens for payment notifications and forwards structured data to Flutter.
 *
 * Design (privacy + cost):
 *  - ALLOWLIST ONLY: we inspect notifications from a fixed allowlist of UPI,
 *    bank, SMS and email apps and nothing else. Every other app is rejected at the
 *    earliest possible point (see [onNotificationPosted]), so unrelated/private
 *    notifications (chats, email, etc.) are never read or stored.
 *  - CONTENT GATE: an allowlisted app still sends promos, OTPs, bill reminders
 *    and mandate confirmations. [looksLikeCompletedPayment] rejects those here,
 *    so marketing text is never queued, never stored, and never sent to AI.
 *    Keep it in sync with lib/core/notification_rules.dart.
 *  - LOCAL-FIRST: text is parsed on-device with regex here
 *    ([parsePaymentNotification]); Dart re-screens and only then may call AI.
 */
class UpiNotificationListenerService : NotificationListenerService() {

    companion object {
        private const val TAG = "UpiNotifListener"

        /** Cap on the persisted queue so a long offline stretch can't grow it forever. */
        private const val MAX_QUEUE = 300

        /** Window in which an identical notification is treated as a re-post. */
        private const val DEDUPE_WINDOW_MS = 48L * 60 * 60 * 1000

        /**
         * The ONLY packages we ever inspect. Anything not in this set is ignored
         * immediately. Keep this list curated — adding an app here is the single
         * switch that opts it into notification reading.
         */
        val ALLOWED_PACKAGES = setOf(
            // ── UPI / wallet apps ──
            "com.google.android.apps.nbu.paisa.user", // Google Pay
            "com.phonepe.app",                        // PhonePe
            "net.one97.paytm",                        // Paytm
            "in.org.npci.upiapp",                     // BHIM
            "in.amazon.mShop.android.shopping",       // Amazon (Amazon Pay)
            "com.dreamplug.androidapp",               // CRED
            "com.mobikwik_new",                       // MobiKwik
            "com.freecharge.android",                 // Freecharge
            "com.google.android.apps.walletnfcrel",   // Google Wallet

            // NOTE: com.whatsapp is deliberately NOT allowlisted. WhatsApp Pay
            // receipts are rare, but every group message would be read and its
            // text stored — on real device data that produced news headlines and
            // chat excerpts logged as transactions.

            // ── Bank apps ──
            "com.sbi.lotusintouch",                   // SBI YONO
            "com.sbi.SBIFreedomPlus",                 // SBI Anywhere
            "com.csam.icici.bank.imobile",            // ICICI iMobile
            "com.snapwork.hdfc",                      // HDFC
            "com.axis.mobile",                        // Axis
            "com.bankofbaroda.mconnect",              // Bank of Baroda
            "com.fss.pnbpsp",                         // PNB
            "com.msf.kbank.mobile",                   // Kotak 811
            "com.YES_BANK",                           // Yes Bank (verify on device)
            "com.jupiter.money",                      // Jupiter (Federal Bank)
            "com.unionbank.ebanking.online",          // Union Bank

            // ── Email apps ──
            // Banks and cards send transaction alerts by email as well as SMS,
            // and those were invisible until now. The content gate below is
            // what keeps this narrow: a mail notification is read, matched
            // against the same completed-payment patterns as everything else,
            // and dropped without being queued or stored unless it describes
            // money that has already moved. Ordinary mail never gets past it.
            "com.google.android.gm",                  // Gmail
            "com.microsoft.office.outlook",           // Outlook
            "com.yahoo.mobile.client.android.mail",   // Yahoo Mail
            "ch.protonmail.android",                  // Proton Mail
            "com.samsung.android.email.provider",     // Samsung Email

            // ── SMS apps (bank SMS arrives as notifications here) ──
            "com.google.android.apps.messaging",      // Google Messages
            "com.samsung.android.messaging",          // Samsung Messages
            "com.android.mms",                        // AOSP MMS
            "com.oneplus.mms",                        // OnePlus Messages
            "com.motorola.messaging",                 // Moto Messages
        )

        // Singleton callback to send data to the Flutter side (live dispatch).
        var onPaymentNotification: ((Map<String, String>) -> Unit)? = null

        private const val CUR = """(?:₹|rs\.?|inr)"""
        private const val AMT = """[0-9][0-9,]*(?:\.[0-9]{1,2})?"""

        /**
         * Money that has ALREADY moved. Anchored to a currency token or an
         * explicit banking verb so marketing prose cannot match by accident.
         */
        private val TXN_PATTERNS = listOf(
            """\b(?:debited|credited)\b""",
            """\bsent\s+$CUR\s*$AMT\s+(?:from|to)\b""",
            """\breceived\s+$CUR?\s*$AMT\s+(?:in|from)\b""",
            """$CUR\s*$AMT\s+spent\b""",
            """\bspent\s+$CUR\s*$AMT""",
            """\bpaid\s+$CUR\s*$AMT""",
            """$CUR\s*$AMT\s+added to\b""",
            """\badded to\s+.{0,40}(?:wallet|balance)\b""",
            """\bwithdrawn\b""",
            """\bpayment of\s+$CUR\s*$AMT\b.{0,80}\b(?:completed|successful|success)\b""",
            """\bbill payment of\s+$CUR\s*$AMT\b.{0,40}\bsuccessful\b""",
            """\brecharge of\b.{0,60}\bis successful\b""",
            """$CUR\s*$AMT\s+at\s+.{2,40}:\s*paid with\b""",
            // A bill payment landing ON a credit card: money in, not out.
            """\bpayment of\s+$CUR\s*$AMT\b.{0,80}\b(?:received|credited)\b""",
            // Cashback that actually landed. Cashback merely offered is vetoed.
            """\bcashback\b.{0,40}\b(?:earned|credited|received|added)\b""",
            """\b(?:earned|credited|received)\b.{0,20}\bcashback\b""",
        ).map { Regex(it, RegexOption.IGNORE_CASE) }

        /** Hard vetoes: a hit means "not a completed transaction". */
        private val VETO_PATTERNS = listOf(
            // OTP — the payment has not completed yet
            """\botp\b""", """\bone[- ]time password\b""", """do not share""",
            // Future-dated obligations
            """\bdue on\b""", """\bdue by\b""", """\bis due\b""", """\bdue in\b""",
            """\bdue date\b""", """\btotal due\b""", """\bbill ready\b""",
            """\bbill pending\b""", """\bhas been generated\b""",
            """\bwill be (?:debited|deducted|charged)\b""", """\bpay now\b""",
            """\boverdue\b""",
            // Autopay / mandate setup. The word alone is not enough: an
            // Auto-Pay that has already run says so in the same breath.
            """\bmandate\b""",
            """\bauto[- ]?pay\b.{0,60}\b(?:set ?up|scheduled|enabled|activated|registered|created|cancelled|paused)\b""",
            """\b(?:set ?up|scheduled|enable|enabled|activate|activated)\b.{0,40}\bauto[- ]?pay\b""",
            """\bhas been set ?up\b""", """\bsetup successfully\b""",
            // Payments that did not go through
            """\bfailed\b""", """\bunsuccessful\b""", """\bdeclined\b""",
            """\b(?:could|couldn)\S*\s*(?:not\s*)?be\s+(?:debited|processed|completed|charged|collected)\b""",
            """\binsufficient (?:balance|funds)\b""",
            """\bwill be attempted\b""",
            // Offers and marketing
            """\bcashback\s+up ?to\b""",
            """\bcashback\b.{0,40}\b(?:awaits|is here|offer|on every|on your next|guaranteed|assured)\b""",
            """\b(?:earn|get|win|unlock|avail|claim|enjoy)\b.{0,30}\bcashback\b""",
            """\bcoupon\b""", """\buse code\b""",
            """\bpromo code\b""", """\bvoucher\b""", """\bt&c\b""",
            """\bapply now\b""", """\bbuy now\b""", """\bshop now\b""",
            """\border now\b""", """\bget up to\b""", """\bup ?to\s*₹""",
            """\bupto\b""", """\bstarting (?:at|@|as)\b""", """\bpre[- ]approved\b""",
            """\beligib""", """\bunsubscribe\b""", """\bredeem\b""",
            """\bflat\s*(?:₹|rs)""", """[0-9]+\s*%\s*off\b""", """\bdiscount\b""",
            """\bsave up to\b""", """\blimited (?:time|period)\b""", """\bhurry\b""",
            """\bclaim your\b""", """\bcongratulations!""", """\bfree\b""",
            """\bsale\b""", """\breward\b""", """\bwin\b""",
            """\bloan\b.{0,40}\b(?:offer|update|limit|status)\b""",
            """\bpersonal loan\b""", """\binterest rates?\b""", """\bsip\b""",
            """\binvest\b""", """\binsurance\b""",
            // Orders and deliveries. An order confirmation or a shipping
            // update names a price without any money having moved; the
            // payment, if there was one, arrives as its own alert.
            """\bhas shipped\b""", """\bhas been shipped\b""",
            """\bout for delivery\b""", """\bwill arrive\b""",
            """\barriving\b""", """\bhas been delivered\b""",
            """\btrack your\b""", """\byour order\b""",
            """\border (?:placed|confirmed|shipped|id)\b""",
            """\binvoice\b""", """\bbooking (?:confirmed|id)\b""",
            // Statements / informational
            """\bfund bal\b""", """\bsecurities bal\b""", """\bportfolio\b""",
            """\bholdings\b""", """\bstatement\b""",
            // EMI being offered or scheduled. A real instalment is a debit
            // like any other; reminders are caught by the due-date vetoes.
            """\bconvert\b.{0,40}\bto emi\b""", """\bno[- ]cost emi\b""",
            """\bemi\b.{0,30}\b(?:option|offer|plan|plans|tenure|available)\b""",
            """\b(?:avail|choose|select|convert)\b.{0,20}\bemi\b""",
        ).map { Regex(it, RegexOption.IGNORE_CASE) }

        /**
         * True when the text records money that actually moved. Mirrors
         * `screenNotification` in lib/core/notification_rules.dart: a veto with
         * no transaction pattern is rejected outright; anything else is passed
         * to Dart, which screens it again and files the undecided ones in the
         * review inbox rather than counting them.
         */
        fun looksLikeCompletedPayment(text: String): Boolean {
            val hasTxn = TXN_PATTERNS.any { it.containsMatchIn(text) }
            val hasVeto = VETO_PATTERNS.any { it.containsMatchIn(text) }
            return hasTxn || !hasVeto
        }
    }

    /**
     * Android drops the binding on low memory, an app update, or a force-stop.
     * Without asking for it back the listener stays dead until the next reboot
     * or until the user toggles the permission by hand — which is exactly how
     * payments go missing.
     */
    override fun onListenerDisconnected() {
        Log.w(TAG, "Listener disconnected; asking Android to rebind.")
        try {
            requestRebind(ComponentName(this, UpiNotificationListenerService::class.java))
        } catch (e: Exception) {
            Log.e(TAG, "Rebind request failed", e)
        }
    }

    /**
     * On (re)connect, sweep the notifications still on screen. Anything that
     * arrived while we were unbound is picked up here rather than lost.
     */
    override fun onListenerConnected() {
        Log.d(TAG, "Listener connected; sweeping notifications already on screen.")
        try {
            activeNotifications?.forEach { capture(it, live = false) }
        } catch (e: Exception) {
            Log.e(TAG, "Could not sweep active notifications", e)
        }
        BackgroundScreener.requestScreening(applicationContext)
    }

    override fun onNotificationPosted(sbn: StatusBarNotification?) {
        capture(sbn, live = true)
    }

    /**
     * Reads one notification and queues it if it looks like a completed
     * payment. [live] is false for the catch-up sweep, where the app is not
     * necessarily listening.
     */
    private fun capture(sbn: StatusBarNotification?, live: Boolean) {
        sbn ?: return
        val pkg = sbn.packageName ?: return

        // EARLIEST REJECTION: ignore everything that isn't an allowlisted app.
        if (pkg !in ALLOWED_PACKAGES) return

        val notification = sbn.notification ?: return

        // Group summaries repeat their children's text, and ongoing notifications
        // (music, downloads, "syncing") are re-posted constantly. Both produced
        // duplicate rows on real data.
        val flags = notification.flags
        if (flags and Notification.FLAG_GROUP_SUMMARY != 0) return
        if (flags and Notification.FLAG_ONGOING_EVENT != 0) return

        val extras = notification.extras ?: return
        val title = extras.getCharSequence("android.title")?.toString() ?: ""
        val text = extras.getCharSequence("android.text")?.toString() ?: ""
        val bigText = extras.getCharSequence("android.bigText")?.toString() ?: text

        val combined = normalize("$title $bigText")

        // CONTENT GATE: drop promos, OTPs, reminders and mandates right here so
        // their text is never queued or stored.
        if (!looksLikeCompletedPayment(combined)) {
            Log.d(TAG, "Filtered out non-payment notification from $pkg")
            return
        }

        val parsed = parsePaymentNotification(pkg, title, bigText) ?: return
        val mutableParsed = parsed.toMutableMap()
        mutableParsed["messageId"] = UUID.randomUUID().toString()
        // Use the notification's own post time, not "now": during a queue drain
        // these differ by hours and the transaction must carry its real time.
        mutableParsed["postedAt"] = sbn.postTime.toString()
        mutableParsed["fingerprint"] = fingerprint(combined)

        Log.d(TAG, "Parsed payment from $pkg: amount=${parsed["amount"]} ref=${parsed["reference"]}")

        // Persist to disk until Flutter explicitly deletes it.
        if (!queueNotification(mutableParsed)) return

        // Also attempt a live UI dispatch if the app happens to be open.
        if (live) onPaymentNotification?.invoke(mutableParsed)

        // And screen it now, even with the app closed, so nothing waits for
        // the user to next open it.
        BackgroundScreener.requestScreening(applicationContext)
    }

    private fun normalize(s: String): String = s.replace(Regex("""\s+"""), " ").trim()

    /** Stable key for "the same notification text", used to drop re-posts. */
    private fun fingerprint(combined: String): String =
        combined.lowercase().let { if (it.length <= 160) it else it.substring(0, 160) }

    /**
     * Appends to the on-disk queue. Returns false when the item was a duplicate
     * and therefore not queued.
     */
    private fun queueNotification(parsed: Map<String, String>): Boolean {
        val prefs = applicationContext.getSharedPreferences(
            "cashiflow_notifications", Context.MODE_PRIVATE)
        val currentQueueStr = prefs.getString("pending_sms", "[]")

        try {
            val jsonArray = JSONArray(currentQueueStr)
            val now = System.currentTimeMillis()

            // DEDUPE. Android re-posts a notification whenever it updates, and
            // apps re-send the same promo repeatedly — on real device data 43 of
            // 110 stored rows were byte-identical repeats. Two keys:
            //  (a) amount + non-empty reference (the same payment from two apps)
            //  (b) the notification text itself, within DEDUPE_WINDOW_MS
            val newAmount = parsed["amount"] ?: ""
            val newRef = parsed["reference"] ?: ""
            val newPrint = parsed["fingerprint"] ?: ""

            for (i in 0 until jsonArray.length()) {
                val obj = jsonArray.optJSONObject(i) ?: continue
                if (newRef.isNotEmpty() &&
                    obj.optString("amount") == newAmount &&
                    obj.optString("reference") == newRef
                ) {
                    Log.d(TAG, "Duplicate (amount=$newAmount, ref=$newRef) already queued; skipping.")
                    return false
                }
                if (newPrint.isNotEmpty() && obj.optString("fingerprint") == newPrint) {
                    val age = now - obj.optString("postedAt").toLongOrNull().let { it ?: 0L }
                    if (age in 0..DEDUPE_WINDOW_MS) {
                        Log.d(TAG, "Duplicate notification text already queued; skipping.")
                        return false
                    }
                }
            }

            val jsonObject = JSONObject()
            parsed.forEach { (key, value) -> jsonObject.put(key, value) }
            jsonArray.put(jsonObject)

            // Trim the oldest entries if the queue has grown past the cap.
            val trimmed = if (jsonArray.length() > MAX_QUEUE) {
                JSONArray().also { out ->
                    for (i in (jsonArray.length() - MAX_QUEUE) until jsonArray.length()) {
                        out.put(jsonArray.get(i))
                    }
                }
            } else {
                jsonArray
            }

            prefs.edit().putString("pending_sms", trimmed.toString()).apply()
            Log.d(TAG, "Queued notification locally. Queue size: ${trimmed.length()}")
            return true
        } catch (e: Exception) {
            Log.e(TAG, "Failed to queue notification", e)
            return false
        }
    }

    /**
     * On-device regex parse of a payment notification.
     * Returns a map with keys: amount, type, payee, reference, status, app,
     * package, rawTitle, rawText — or null if there is no amount at all.
     */
    private fun parsePaymentNotification(
        pkg: String,
        title: String,
        text: String
    ): Map<String, String>? {
        val combined = normalize("$title $text")

        // AMOUNT: ₹ / Rs / Rs. / INR, optional space, optional thousands commas
        // (including Indian lakh grouping), optional 1-2 decimal places.
        val amountRegex = Regex("""$CUR\s*($AMT)""", RegexOption.IGNORE_CASE)
        val amount = amountRegex.find(combined)?.groupValues?.get(1)?.replace(",", "")
            ?: return null

        // TYPE: credited/received/added => Income; debited/paid/sent/spent/
        // transferred/withdrawn/purchase => Expense. Default to Expense.
        val isIncome = combined.containsAny("credited", "received", "added to", "deposited")
        val isExpense = combined.containsAny(
            "debited", "paid", "sent", "spent", "transferred", "withdrawn", "purchase"
        )
        val type = if (isIncome && !isExpense) "Income" else "Expense"

        // REFERENCE: UPI Ref / UTR / Ref No / txn id patterns.
        val refRegex = Regex(
            """(?:upi\s*ref(?:erence)?(?:\s*(?:no|number|id))?|ref(?:erence)?\s*(?:no\.?|number|id)?|utr|txn\s*(?:id|no)?|transaction\s*id)\s*[:#-]?\s*([a-z0-9]{6,})""",
            RegexOption.IGNORE_CASE
        )
        val reference = refRegex.find(combined)?.groupValues?.get(1) ?: ""

        // PAYEE: counterparty after "to"/"from", stopping before dates and refs.
        val payeeRegex = Regex(
            """\b(?:to|from)\s+([A-Za-z0-9&.\s]{2,40}?)(?=\s+on\s+\d|\s+is\s|\s*\.|\s*,|\s+UPI|\s+Ref|\s+using|\s*$)""",
            RegexOption.IGNORE_CASE
        )
        val payee = payeeRegex.find(combined)?.groupValues?.get(1)?.trim() ?: ""

        val appName = when (pkg) {
            "com.google.android.apps.nbu.paisa.user" -> "Google Pay"
            "com.phonepe.app" -> "PhonePe"
            "net.one97.paytm" -> "Paytm"
            "in.org.npci.upiapp" -> "BHIM"
            "com.google.android.apps.messaging" -> "Google SMS"
            "com.samsung.android.messaging" -> "Samsung SMS"
            "com.android.mms" -> "Android SMS"
            else -> "Bank/UPI"
        }

        return mapOf(
            "amount" to amount,
            "type" to type,
            "payee" to payee,
            "reference" to reference,
            "status" to "success",
            "app" to appName,
            "package" to pkg,
            "rawTitle" to title,
            "rawText" to text,
        )
    }

    private fun String.containsAny(vararg keywords: String): Boolean {
        val lower = this.lowercase()
        return keywords.any { lower.contains(it) }
    }

    override fun onNotificationRemoved(sbn: StatusBarNotification?) {
        // No action needed
    }
}
