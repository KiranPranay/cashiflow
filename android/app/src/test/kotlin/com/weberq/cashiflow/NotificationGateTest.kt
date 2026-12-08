package com.weberq.cashiflow

import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Covers the native content gate, which screens every notification before Dart
 * ever sees it.
 *
 * The Dart side has `native_gate_sync_test.dart` comparing the two pattern
 * lists string by string, but that cannot prove the Kotlin copies are valid
 * here: `java.util.regex` and Dart's RegExp are not the same dialect, and the
 * lists are built at class-load through `Regex(it)`. A pattern this JVM will
 * not accept therefore throws `PatternSyntaxException` during class
 * initialisation and takes the listener down with it — at runtime, on a user's
 * phone, where the symptom is that payments silently stop being captured.
 *
 * Compiling the app does not catch that. Touching the companion object does,
 * because that is what forces all 100 patterns to be built.
 */
class NotificationGateTest {

    /** Forces both pattern lists to compile. Throws if any is malformed. */
    private fun screen(text: String) =
        UpiNotificationListenerService.looksLikeCompletedPayment(text)

    @Test
    fun `every pattern in the gate compiles on this JVM`() {
        // The call is incidental; surviving it is the assertion. If a single
        // pattern were invalid this would fail with
        // ExceptionInInitializerError rather than a wrong answer.
        screen("warm the class up")
    }

    @Test
    fun `money that moved gets through`() {
        assertTrue(screen("Sent Rs.66.43 from Kotak Bank A/c X9198 to K459 KFC"))
        assertTrue(screen("INR 1,250.00 has been debited from your A/c XX9198"))
        assertTrue(screen("Received Rs.1000.00 from a payer in your a/c XX9198"))
    }

    @Test
    fun `cashback that landed gets through, cashback on offer does not`() {
        assertTrue(screen("CASHBACK EARNED Rs.3.00 on your transaction"))
        assertTrue(screen("Received Cashback from an app Rs.2"))
        assertFalse(screen("Earn cashback of Rs.100 on your next order. T&C apply."))
        assertFalse(screen("Get cashback up to Rs.500 on every bill payment."))
    }

    @Test
    fun `a real EMI instalment gets through, the EMI pitch does not`() {
        assertTrue(
            screen("INR 11,693.00 has been debited from your A/c XX0000 towards EMI instalment")
        )
        assertFalse(screen("Convert your Rs.9,999 purchase to EMI at no-cost. Apply now."))
        assertFalse(screen("No-cost EMI option available on your card"))
    }

    @Test
    fun `an Auto-Pay that ran gets through, one that failed or is pending does not`() {
        // The hyphenated spelling is the one banks actually send, and the old
        // `\bautopay\b` never matched it.
        assertTrue(screen("Auto-Pay of Rs.199.00 debited via UPI from A/c XX0000"))
        assertFalse(screen("Your Auto-Pay of Rs.199.00 failed. Please retry."))
        assertFalse(screen("Auto-Pay for Rs.199.00 has been set up towards a merchant"))
    }

    @Test
    fun `a veto alongside a payment verb is deferred to Dart, not dropped here`() {
        // This gate is `hasTxn || !hasVeto`, so a text carrying both a payment
        // verb and a veto is passed on rather than decided. That is on purpose:
        // dropping it here would be final and silent, whereas Dart has the
        // conflict logic and sends the ambiguous ones to the review inbox where
        // the user can see them.
        //
        // "will be debited" is the plainest case — vetoed as future-dated, but
        // "debited" is a payment verb, so the native side defers.
        assertTrue(screen("Rs.199.00 will be debited tomorrow via Auto-Pay"))
        assertTrue(screen("Auto-Pay of Rs.449.00 could not be debited"))
        assertTrue(screen("Salary credited. FREE Silver Jewellery worth Rs.15,000. Unsubscribe"))
    }

    @Test
    fun `promos, OTPs and reminders are dropped before Dart runs`() {
        assertFalse(screen("DO NOT SHARE OTP WITH ANYONE! 030286 is the OTP for txn of INR 948.00"))
        assertFalse(screen("Loan EMI of Rs.3,758 is due on 2nd Sep."))
        assertFalse(screen("FLAT Rs.50 OFF — use code GOLD300. Unsubscribe"))
        assertFalse(screen("Your order of Rs.499 has shipped and will arrive Tuesday."))
    }

    @Test
    fun `a payment arriving on a credit card gets through`() {
        assertTrue(
            screen("Payment of INR 500.00 has been received towards your Credit Card XX4644")
        )
    }
}
