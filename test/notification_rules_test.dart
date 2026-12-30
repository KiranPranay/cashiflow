import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:cashi_flow/core/notification_rules.dart';

/// These tests run against `fixtures_notifications.json` — 81 distinct
/// notifications captured from a real device, hand-labelled for whether they
/// record a completed money movement. The gate must never accept a promo (a
/// false accept puts junk in the user's ledger) and must never hard-reject a
/// real payment (that loses money silently); it is allowed to leave a
/// genuinely ambiguous item undecided, which sends it to the review inbox.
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
    // 49 promos in the fixture; the rules kill 41 of them outright. The rest
    // borrow a payment verb and go to the review inbox instead.
    expect(rejected.length / promos.length, greaterThan(0.8));
  });

  test('auto-accepts the clear bank/UPI transaction texts', () {
    final real = fixtures.where((f) => f['isTransaction'] == true);
    final accepted = real.where((f) =>
        screenNotification('', f['text'] as String).verdict == ScreenVerdict.transaction);
    // 29 of 32 are accepted outright; the three left undecided also carry
    // promotional wording, so they are reviewed rather than counted.
    expect(accepted.length / real.length, greaterThan(0.85));
  });

  test('never hard-rejects a real transaction', () {
    final wrongly = <String>[];
    for (final f in fixtures) {
      if (f['isTransaction'] != true) continue;
      final r = screenNotification('', f['text'] as String);
      if (r.verdict == ScreenVerdict.rejected) {
        wrongly.add((f['text'] as String).replaceAll('\n', ' '));
      }
    }
    // A dropped payment is money that silently never reaches the ledger, so
    // unlike a false accept there is nothing in the app to notice it by.
    expect(wrongly, isEmpty,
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

    test('accepts cashback that actually landed', () {
      // Money really did arrive, so it belongs in the ledger. The old blanket
      // "cashback" veto threw every one of these away.
      final r = screenNotification('Cashback credited',
          'Rs.35.00 credited to your MobiKwik wallet as cashback for order MK99812.');
      expect(r.verdict, ScreenVerdict.transaction);
      expect(r.amount, 35.0);
      expect(r.type, 'Income');

      final earned = screenNotification('Slice', 'CASHBACK EARNED Rs.3.00');
      expect(earned.verdict, ScreenVerdict.transaction);
      expect(earned.amount, 3.0);
      expect(earned.type, 'Income');

      final phonepe =
          screenNotification('PhonePe', 'Received Cashback from PhonePe Rs.2');
      expect(phonepe.verdict, ScreenVerdict.transaction);
      expect(phonepe.amount, 2.0);
      expect(phonepe.type, 'Income');
    });

    test('still rejects cashback that is only being offered', () {
      for (final promo in [
        'Your cashback of Rs.10 is here! Shop now.',
        'Earn cashback of Rs.100 on your next order.',
        'Get cashback up to Rs.500 on every bill payment.',
        'Flat Rs.50 cashback assured on recharges.',
      ]) {
        expect(screenNotification('Offer', promo).verdict,
            ScreenVerdict.rejected, reason: promo);
      }
    });

    test('never auto-accepts a promo that borrows banking words', () {
      // This promo alone produced 14 rows worth Rs.15,000 each of phantom
      // income in the captured device data. "credited" is a real transaction
      // verb, so the rules cannot reject it outright — but they must not
      // accept it either. Undecided keeps it in the review inbox, where it is
      // visible without being counted.
      final r = screenNotification('Heer by GIVA',
          'Salary credited. First swipe decided. FREE Silver Jewellery worth '
          'Rs.15,000. Unsubscribe');
      expect(r.verdict, ScreenVerdict.unsure);
      expect(r.verdict, isNot(ScreenVerdict.transaction));
    });

    test('records a real EMI instalment and still drops the EMI pitch', () {
      final charged = screenNotification('AX-AXISBK-S',
          'INR 11,693.00 has been debited from your A/c XX0000 on 05-11-26 '
          'towards EMI instalment. UPI Ref 900000111222.');
      expect(charged.verdict, ScreenVerdict.transaction);
      expect(charged.amount, 11693.0);
      expect(charged.type, 'Expense');

      for (final pitch in [
        'Convert your Rs.9,999 purchase to EMI at no cost.',
        'No-cost EMI option available on your card for Rs.25,000.',
        'Avail EMI on transactions above Rs.3,000.',
      ]) {
        expect(screenNotification('Axis Bank', pitch).verdict,
            ScreenVerdict.rejected, reason: pitch);
      }
    });

    test('tells a completed Auto-Pay from one scheduled or failed', () {
      // "autopay" never matched the hyphenated spelling banks actually send,
      // so every Auto-Pay notice — including the failures — was stored as a
      // real spend.
      final debited = screenNotification('UPI Auto-Pay',
          'Auto-Pay of Rs.199.00 for Spotify debited via UPI from A/c XX0000 '
          'on 02-12-26. UPI Ref 700000222333.');
      expect(debited.verdict, ScreenVerdict.transaction);
      expect(debited.amount, 199.0);

      for (final notYet in [
        'Your Auto-Pay of Rs.199.00 for Spotify failed. Please retry.',
        'Auto-Pay of Rs.199.00 could not be debited due to insufficient balance.',
        'Auto-Pay for Rs.199.00 has been set up towards Spotify.',
        'Rs.199.00 will be debited tomorrow via Auto-Pay.',
      ]) {
        expect(screenNotification('UPI Auto-Pay', notYet).verdict,
            isNot(ScreenVerdict.transaction), reason: notYet);
      }
    });

    test('takes the amount that moved, not the balance or the limit', () {
      // "available credit limit is INR 22,009.91" was being read as a
      // Rs.22,009.91 spend, because the first currency figure in the text won.
      final spend = screenNotification('Axis Bank',
          'Transaction of INR 500.00 made on your card XX4644 at SWIGGY. '
          'Your available credit limit is INR 22,009.91.');
      expect(spend.amount, 500.0);

      final withBalance = screenNotification('Kotak Bank Alerts',
          'Rs.948.00 spent via Kotak Debit Card XX0000 at SWIGGY on 28/08/26. '
          'Avl bal Rs.52.00');
      expect(withBalance.amount, 948.0);

      // A balance-only alert states a position and no movement at all, so
      // there is no amount to record.
      expect(
          screenNotification('Kotak Bank Alerts',
                  'Your A/c XX0000 available balance is Rs.12,345.67.')
              .amount,
          isNull);
      expect(movedAmountIn('Credit limit of Rs.1,47,000 on your card.'), isNull);
    });

    test('reads a payment made towards a credit card as money in', () {
      // A card bill payment reduces what is owed, so on the card it is income.
      // "received towards" matched no accept pattern, so these arrived
      // undecided and were filed as card spends — doubling the debt.
      final r = screenNotification('Axis Bank',
          'Payment of INR 500.00 has been received towards your Axis Bank '
          'Credit Card XX4644 on 06-12-26.');
      expect(r.verdict, ScreenVerdict.transaction);
      expect(r.amount, 500.0);
      expect(r.type, 'Income');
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

  // A payment of 150 from my father arrived as an expense of 150 on the same
  // account, because its text says both "received" and "sent" and a tie went
  // to Expense. These hold the fix: where the money came to rest decides.
  group('which way the money went', () {
    String way(String text) => screenNotification('', text).type;

    test('money sent to your own account came in', () {
      expect(
        way('Money received : PCHINNI has sent \u20b9150 to your bank account '
            'Axis Bank-7700'),
        'Income',
      );
    });

    test('money taken from your own account went out', () {
      expect(way('Rs.2000 debited from your a/c XX4821 for purchase at SWIGGY'),
          'Expense');
      expect(way('You have sent Rs.500 from your account to Ramesh'), 'Expense');
    });

    test('an account mentioned but not paid into is not an arrival', () {
      // "to your account" here describes what the subscription is attached
      // to, not where the money went.
      expect(way('Rs 299 debited for Netflix subscription linked to your account'),
          'Expense');
    });

    test('plain debits and credits are unchanged', () {
      expect(
        way('VM-AXISBK-S : INR 147.00 debited A/c no. XX7700 29-12-26, 19:45:16 '
            'UPI/P2M/636333566150/Reddys chicken mark'),
        'Expense',
      );
      expect(way('Rs 5000 credited to your a/c XX7700 by NEFT'), 'Income');
      expect(way('Rs.1200 paid to Amazon from your HDFC card'), 'Expense');
      expect(way('INR 350 spent on your ICICI card at BIGBASKET'), 'Expense');
      expect(way('Refund of Rs.250 processed to your account'), 'Income');
      expect(way('Payment of Rs.3000 received towards your card'), 'Income');
    });

    test('both sides named falls back to the keywords', () {
      // Neither direction wins, so the old reading stands rather than a coin
      // toss dressed up as a decision.
      expect(way('Rs.100 transferred from your a/c XX1 to your a/c XX2'),
          'Expense');
    });
  });

  group('the sender named before the verb', () {
    test('a payment in is titled with who sent it', () {
      final r = screenNotification('',
          'Money received : PCHINNI has sent \u20b9150 to your bank account '
          'Axis Bank-7700');
      expect(r.merchant, 'PCHINNI');
      expect(r.amount, 150.0);
    });

    test('a payee named after the verb still wins', () {
      // The sender reading must not reach past a real payee.
      expect(
        screenNotification('', 'Rs.2000 debited from your a/c XX4821 for '
                'purchase at SWIGGY')
            .merchant,
        contains('SWIGGY'),
      );
    });

    test('"you have sent" is not read as a person', () {
      expect(kSenderRe.hasMatch('You have sent Rs.500 to Ramesh'), isFalse);
    });
  });
}
