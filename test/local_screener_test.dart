import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/data/services/local_screener.dart';

/// The model on the device is allowed a second opinion, inside bounds it cannot
/// argue its way out of. These are the bounds. The point of testing them rather
/// than the model is that the model changes and these must not: whatever it
/// answers, the rules' zero-false-accept record has to survive it.
void main() {
  /// The veto a soft rejection reports, taken from the list itself so the test
  /// cannot drift from it.
  final softReason = kSoftVetoPatterns.first.pattern;
  final hardReason = kHardVetoPatterns.first.pattern;

  ScreeningDecision decide(
    ScreenVerdict verdict,
    ScreenKind? kind, {
    String? reason,
    bool hasAmount = true,
  }) =>
      decideWithModel(
        verdict: verdict,
        rejectReason: reason,
        hasAmount: hasAmount,
        kind: kind,
      );

  group('what the model is asked', () {
    test('it is not asked about a capture the rules settled', () {
      expect(
        worthAsking(
            verdict: ScreenVerdict.transaction,
            rejectReason: null,
            hasAmount: true),
        isFalse,
        reason: 'that verdict stands, and asking could only weaken it',
      );
    });

    test('it is asked about every undecided capture', () {
      expect(
        worthAsking(
            verdict: ScreenVerdict.unsure,
            rejectReason: null,
            hasAmount: false),
        isTrue,
      );
    });

    test('it is asked about a soft rejection that named an amount', () {
      expect(
        worthAsking(
            verdict: ScreenVerdict.rejected,
            rejectReason: softReason,
            hasAmount: true),
        isTrue,
      );
    });

    test('it is not asked about a rejection with no amount in it', () {
      expect(
        worthAsking(
            verdict: ScreenVerdict.rejected,
            rejectReason: softReason,
            hasAmount: false),
        isFalse,
        reason: 'an advert with no figure in it cannot be a payment',
      );
    });

    test('it is not asked to argue with a hard veto', () {
      expect(
        worthAsking(
            verdict: ScreenVerdict.rejected,
            rejectReason: hardReason,
            hasAmount: true),
        isFalse,
        reason: 'the text itself says the money has not moved',
      );
    });

    test('the hard and soft lists together are the list that is applied', () {
      expect(kVetoPatterns.map((r) => r.pattern).toList(),
          [...kHardVetoPatterns, ...kSoftVetoPatterns].map((r) => r.pattern));
      expect(isHardVeto(hardReason), isTrue);
      expect(isHardVeto(softReason), isFalse);
      expect(isHardVeto(null), isFalse);
    });
  });

  group('what it is allowed to change', () {
    test('a settled payment is never touched, whatever it answers', () {
      for (final kind in ScreenKind.values) {
        expect(decide(ScreenVerdict.transaction, kind).action,
            ScreenAction.unchanged,
            reason: kind.label);
      }
    });

    test('silence changes nothing', () {
      expect(decide(ScreenVerdict.unsure, null).action, ScreenAction.unchanged);
      expect(
        decide(ScreenVerdict.rejected, null, reason: softReason).action,
        ScreenAction.unchanged,
      );
    });

    test('an undecided advert is dropped, and says what it was read as', () {
      final decision = decide(ScreenVerdict.unsure, ScreenKind.promotion);
      expect(decision.action, ScreenAction.drop);
      expect(decision.note, contains('an advert or offer'));
    });

    test('a reminder, a failure and a chat message are dropped too', () {
      for (final kind in [
        ScreenKind.reminder,
        ScreenKind.failedOrPending,
        ScreenKind.somethingElse,
      ]) {
        expect(decide(ScreenVerdict.unsure, kind).action, ScreenAction.drop,
            reason: kind.label);
      }
    });

    test('an undecided payment reaches the inbox, never the ledger', () {
      final decision =
          decide(ScreenVerdict.unsure, ScreenKind.completedPayment);
      expect(decision.action, ScreenAction.review);
      expect(decision.note, contains('completed payment'));
    });

    test('a soft rejection it reads as a payment comes back for checking', () {
      final decision = decide(ScreenVerdict.rejected,
          ScreenKind.completedPayment,
          reason: softReason);
      expect(decision.action, ScreenAction.review);
      expect(decision.note, contains('checked'));
    });

    test('a soft rejection it agrees with stays rejected', () {
      expect(
        decide(ScreenVerdict.rejected, ScreenKind.promotion,
                reason: softReason)
            .action,
        ScreenAction.unchanged,
      );
    });

    test('a hard rejection cannot be appealed, even called a payment', () {
      expect(
        decide(ScreenVerdict.rejected, ScreenKind.completedPayment,
                reason: hardReason)
            .action,
        ScreenAction.unchanged,
      );
    });

    test('a rejection with no amount cannot be appealed either', () {
      expect(
        decide(ScreenVerdict.rejected, ScreenKind.completedPayment,
                reason: softReason, hasAmount: false)
            .action,
        ScreenAction.unchanged,
      );
    });

    test('nothing it can answer files a payment on its own', () {
      // There is no "file it" action to reach. Said as a test because the
      // temptation to add one — to spare the user a tap — is exactly what the
      // rules' zero-false-accept record would pay for.
      expect(ScreenAction.values, [
        ScreenAction.unchanged,
        ScreenAction.drop,
        ScreenAction.review,
      ]);
    });
  });

  group('going back over an inbox filled by the old screening', () {
    bool dropped(ScreenVerdict verdict, ScreenKind? kind,
            {String? reason, bool hasAmount = true}) =>
        wouldBeDroppedNow(
            verdict: verdict,
            rejectReason: reason,
            hasAmount: hasAmount,
            kind: kind);

    test('a capture the rules call a payment is never re-judged', () {
      for (final kind in ScreenKind.values) {
        expect(dropped(ScreenVerdict.transaction, kind), isFalse,
            reason: kind.label);
      }
    });

    test('an advert the rules could not settle goes', () {
      expect(dropped(ScreenVerdict.unsure, ScreenKind.promotion), isTrue);
      expect(dropped(ScreenVerdict.unsure, ScreenKind.completedPayment),
          isFalse);
    });

    test('without an answer, an undecided capture is left where it is', () {
      expect(dropped(ScreenVerdict.unsure, null), isFalse,
          reason: 'silence is not a verdict, and this one is already visible');
    });

    test('one the rules reject goes, answer or no answer', () {
      expect(dropped(ScreenVerdict.rejected, null, reason: softReason), isTrue);
      expect(dropped(ScreenVerdict.rejected, ScreenKind.promotion,
              reason: softReason),
          isTrue);
      expect(dropped(ScreenVerdict.rejected, ScreenKind.completedPayment,
              reason: hardReason),
          isTrue,
          reason: 'a hard veto cannot be appealed on a re-check either');
    });

    test('unless the model reads it as a payment, on an appealable veto', () {
      expect(
        dropped(ScreenVerdict.rejected, ScreenKind.completedPayment,
            reason: softReason),
        isFalse,
      );
    });
  });

  group('the question and the answer', () {
    test('the prompt offers exactly the options that can be matched', () {
      final prompt = buildScreeningPrompt('Rs.100 debited.');
      for (final choice in kScreenChoices) {
        expect(prompt, contains('- $choice'));
        expect(matchScreeningReply(choice), isNotNull);
      }
    });

    test('the message is given whole, not summarised', () {
      const text = 'Sent Rs.66.43 from Kotak Bank A/c X9198 to KFC MOOSAPET '
          'on 29-08-26. UPI Ref 624161632089.';
      expect(buildScreeningPrompt(text), contains(text));
    });

    test('the reply is read even when a backend pads it', () {
      expect(matchScreeningReply('  A Completed Payment  '),
          ScreenKind.completedPayment);
      expect(matchScreeningReply('This is an advert or offer.'),
          ScreenKind.promotion);
    });

    test('an answer that is not an option is no answer', () {
      expect(matchScreeningReply('maybe'), isNull);
      expect(matchScreeningReply(''), isNull);
      expect(matchScreeningReply(null), isNull);
    });

    test('the parsed fields survive a rejection, so an appeal has something '
        'to record', () {
      // Before this, a rejection returned the verdict alone — so a capture
      // brought back by the model arrived with no amount and was skipped as
      // unparseable, which made the appeal pointless.
      final result = screenNotification('HDFC Bank',
          'Your A/c XX1234 was charged Rs.499.00 for Netflix. Invoice attached.');
      expect(result.verdict, ScreenVerdict.rejected);
      expect(result.amount, 499.00);
      expect(isHardVeto(result.rejectReason), isFalse,
          reason: 'an invoice mention is appealable, not conclusive');
    });
  });
}
