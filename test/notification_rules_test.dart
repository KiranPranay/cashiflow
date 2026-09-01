import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/core/notification_rules.dart';

/// These tests run against `fixtures_notifications.json` — 67 distinct
/// notifications captured from a real device, hand-labelled for whether they
/// record a completed money movement. The gate must never accept a promo
/// (a false accept puts junk in the user's ledger); it is allowed to punt to
/// the AI screener when genuinely ambiguous.
void main() {
  late List<Map<String, dynamic>> fixtures;

  setUpAll(() {
    final raw = File('test/fixtures_notifications.json').readAsStringSync();
    fixtures = (jsonDecode(raw) as List).cast<Map<String, dynamic>>();
  });

  test('never accepts a non-transaction (zero false accepts)', () {
    final falseAccepts = <String>[];
    for (final f in fixtures) {
      final r = screenNotification('', f['text'] as String);
      if (r.verdict == ScreenVerdict.transaction && f['isTransaction'] != true) {
        falseAccepts.add((f['text'] as String).replaceAll('\n', ' '));
      }
    }
    expect(falseAccepts, isEmpty,
        reason: 'promotional notifications leaked into the ledger:\n'
            '${falseAccepts.join('\n')}');
  });

  test('rejects the bulk of promotional noise without a network call', () {
    final promos = fixtures.where((f) => f['isTransaction'] != true);
    final rejected = promos.where((f) =>
        screenNotification('', f['text'] as String).verdict == ScreenVerdict.rejected);
    // 41 promos in the fixture; the rules must kill at least 80% locally.
    expect(rejected.length / promos.length, greaterThan(0.8));
  });

  test('auto-accepts the clear bank/UPI transaction texts', () {
    final real = fixtures.where((f) => f['isTransaction'] == true);
    final accepted = real.where((f) =>
        screenNotification('', f['text'] as String).verdict == ScreenVerdict.transaction);
    expect(accepted.length / real.length, greaterThan(0.8));
  });

  test('real transactions are never hard-rejected except known-borderline', () {
    final wrongly = <String>[];
    for (final f in fixtures) {
      if (f['isTransaction'] != true) continue;
      final r = screenNotification('', f['text'] as String);
      if (r.verdict == ScreenVerdict.rejected) {
        wrongly.add((f['text'] as String).replaceAll('\n', ' '));
      }
    }
    // Only "Your cashback of ₹10 is here!" — a promo-shaped credit with no
    // completed-payment verb. Losing it is preferable to admitting promos.
    expect(wrongly.length, lessThanOrEqualTo(1),
        reason: 'unexpectedly dropped real transactions:\n${wrongly.join('\n')}');
  });

  group('field extraction', () {
    test('parses a Kotak debit SMS', () {
      final r = screenNotification('AD-KOTAKB-S',
          'Sent Rs.66.43 from Kotak Bank A/c X9198 to K459 KFC MOOSAPET on 29-08-26. '
          'UPI Ref 624161632089. Not done by you? Tap https://kotak.bank.in/KBANKT/Fraud');
      expect(r.verdict, ScreenVerdict.transaction);
      expect(r.amount, 66.43);
      expect(r.type, 'Expense');
      expect(r.reference, '624161632089');
      expect(r.accountTail, '9198');
      expect(r.merchant, contains('KFC'));
    });

    test('parses a credit and marks it as income', () {
      final r = screenNotification('JD-KOTAKD-S',
          'Received Rs.1000.00 from JANNU SANNIDHI in your Kotak811 a/c XX9198 on '
          '29-Aug-26. UPI ref no. 660700397058.');
      expect(r.verdict, ScreenVerdict.transaction);
      expect(r.amount, 1000.0);
      expect(r.type, 'Income');
      expect(r.reference, '660700397058');
    });

    test('handles Indian lakh grouping', () {
      expect(parseIndianAmount('10,00,000'), 1000000.0);
      expect(parseIndianAmount('1,234.50'), 1234.50);
    });

    test('vetoes an OTP even though it carries an amount', () {
      final r = screenNotification('AX-KOTAKB-S',
          'DO NOT SHARE OTP WITH ANYONE!030286 is the OTP for txn of INR 948.00 at '
          'SWIGGY INS using Kotak Bank Card 2051 (valid for 3 mins).');
      expect(r.verdict, ScreenVerdict.rejected);
    });

    test('vetoes a future-dated EMI reminder', () {
      final r = screenNotification('EMI Due in 5 Days!',
          'Loan EMI of Rs.3,758 for Kotak Mahindra Bank is due on 2nd Sep.');
      expect(r.verdict, ScreenVerdict.rejected);
    });

    test('vetoes an autopay mandate creation', () {
      final r = screenNotification('AX-AXISBK-S',
          'Your UPI ASPRESENTED mandate has been successfully created towards '
          'Google Play from 28-08-26 to 31-12-36 for INR 399.00 - Axis Bank');
      expect(r.verdict, ScreenVerdict.rejected);
    });

    test('routes a credited cashback to the AI rather than dropping it', () {
      // "cashback" is a veto word but "credited" is a transaction pattern.
      // The conflict must escalate, not reject: money really did land.
      final r = screenNotification('Cashback credited',
          'Rs.35.00 credited to your MobiKwik wallet as cashback for order MK99812.');
      expect(r.verdict, ScreenVerdict.unsure);
      expect(r.amount, 35.0);
    });

    test('never auto-accepts a promo that borrows banking words', () {
      // This promo alone produced 14 rows worth Rs.15,000 each of phantom
      // income in the captured device data. "credited" is a real transaction
      // verb, so the rules cannot reject it outright — but they must not
      // accept it either. It escalates, and the AI screener rejects it.
      final r = screenNotification('Heer by GIVA',
          'Salary credited. First swipe decided. FREE Silver Jewellery worth '
          'Rs.15,000. Unsubscribe');
      expect(r.verdict, ScreenVerdict.unsure);
      expect(r.verdict, isNot(ScreenVerdict.transaction));
    });

    test('reads the balance a bank states in its own message', () {
      expect(
          statedBalanceIn('Rs.948.00 spent via Kotak Debit Card XX0000 at SWIGGY '
              'INSTA MART GR on 28/08/2026. Avl bal Rs.52.00'),
          52.0);
      expect(
          statedBalanceIn('Rs 200.00 added to Amazon Pay Wallet. '
              'Updated Balance: 663.84'),
          663.84);
      expect(statedBalanceIn('Available balance is Rs. 12,345.67'), 12345.67);
      expect(statedBalanceIn(null), isNull);
      expect(statedBalanceIn('Sent Rs.70.00 from Kotak Bank A/c X0000'), isNull);
    });

    test('accepts a bank alert that arrived by email', () {
      // Banks send the same alerts by mail as by SMS, and those were invisible
      // until email apps were allowlisted. The shape differs — sender in the
      // title, the alert in the body — but the money words are the same.
      final r = screenNotification('Kotak Bank Alerts',
          'Dear Customer, INR 1,250.00 has been debited from your A/c XX9198 on '
          '01-09-26 towards SWIGGY. Not you? Call us.');
      expect(r.verdict, ScreenVerdict.transaction);
      expect(r.amount, 1250.0);
      expect(r.type, 'Expense');
    });

    test('ordinary mail is rejected outright, not merely left undecided', () {
      // Undecided is not good enough any more: nothing downstream vetoes an
      // ambiguous item, so anything not rejected here becomes a transaction.
      // A shipping mail naming a price used to land in the inbox as a payment.
      for (final mail in [
        ['Your Amazon order', 'Your order of Rs.499 has shipped and will arrive Tuesday.'],
        ['Amazon.in', 'Your order of Rs.1,299 is out for delivery.'],
        ['Swiggy', 'Order placed. Rs.320 — track your order here.'],
        ['Netflix', 'Your monthly statement is ready to view.'],
        ['Zomato', 'Invoice for Rs.450 is attached.'],
      ]) {
        expect(screenNotification(mail[0], mail[1]).verdict, ScreenVerdict.rejected,
            reason: mail[1]);
      }
    });

    test('a real bank alert survives the order-and-delivery vetoes', () {
      // The new vetoes must not swallow genuine debits that mention a shop.
      final r = screenNotification('Kotak Bank Alerts',
          'INR 1250.00 has been debited from your A/c XX9198 towards SWIGGY '
          'INSTAMART. UPI Ref 950000111222.');
      expect(r.verdict, ScreenVerdict.transaction);
      expect(r.merchant, contains('SWIGGY'));
    });

    test('reads the counterparty out of the phrasings banks use in email', () {
      String payee(String text) => screenNotification('Bank', text).merchant;
      expect(payee('INR 500.00 debited towards APOLLO PHARMACY on 01-09-26.'),
          contains('APOLLO'));
      expect(payee('Rs.66.43 spent at K459 KFC MOOSAPET on 29-08-26.'),
          contains('KFC'));
      expect(payee('Sent Rs.70.00 from Kotak A/c to PVR INOX Limited on 29-08-26.'),
          contains('PVR'));
    });

    test('fingerprints identical re-posts identically', () {
      const a = 'Noice : FLAT Rs.50 OFF\nWhat a NOICE treat!';
      const b = 'Noice : FLAT Rs.50 OFF   What a NOICE treat!';
      expect(notificationFingerprint('', a), notificationFingerprint('', b));
    });
  });
}
