import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/reversals.dart';
import 'package:cashi_flow/domain/review_reasons.dart' show kUnknownAccountId;
import 'package:cashi_flow/domain/spending.dart';

const _kotak = 'kotak-bank';
const _axis = 'axis-bank';

TransactionModel row({
  required String id,
  required double amount,
  required String type,
  required DateTime at,
  String account = _kotak,
  String? reference,
  String status = 'success',
  String? destination,
  bool isSelfTransfer = false,
  String? categoryId = 'transport',
}) =>
    TransactionModel(
      id: id,
      amount: amount,
      timestamp: at,
      title: 'Uber India',
      type: type,
      accountId: account,
      categoryId: categoryId,
      referenceNumber: reference,
      status: status,
      destinationAccountId: destination,
      isSelfTransfer: isSelfTransfer,
    );

ReversalLeg leg({
  required double amount,
  required String type,
  required DateTime at,
  String account = _kotak,
  String? reference,
}) =>
    ReversalLeg(
      amount: amount,
      type: type,
      accountId: account,
      timestamp: at,
      reference: reference,
    );

void main() {
  final charged = DateTime(2026, 10, 23, 9, 23);

  group('finding the charge a credit undoes', () {
    test('a shared reference on one account is enough to act on', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 27)),
          reference: '629503866371',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: '629503866371',
          ),
        ],
      );

      expect(found, isNotNull);
      expect(found!.original.id, 'charge');
      expect(found.evidence, ReversalEvidence.sharedReference);
      expect(found.canFileWithoutChecking, isTrue);
    });

    test('the same shape on two accounts is a transfer, not a reversal', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 27)),
          account: _axis,
          reference: '629503866371',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: '629503866371',
          ),
        ],
      );

      expect(found, isNull);
    });

    test('without a reference the amount alone is not acted on', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 27)),
        ),
        ledger: [
          row(id: 'charge', amount: 28.19, type: 'Expense', at: charged),
        ],
      );

      expect(found, isNotNull);
      expect(found!.evidence, ReversalEvidence.amountAndDirection);
      expect(found.canFileWithoutChecking, isFalse,
          reason: 'a same-day refund for a real purchase looks like this too');
    });

    test('two references that disagree are two different movements', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 5)),
          reference: 'bbb',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: 'aaa',
          ),
        ],
      );

      expect(found, isNull);
    });

    test('a credit days later is a refund, not a reversal', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(days: 3)),
        ),
        ledger: [
          row(id: 'charge', amount: 28.19, type: 'Expense', at: charged),
        ],
      );

      expect(found, isNull);
    });

    test('a shared reference still matches across a slow delivery', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(hours: 30)),
          reference: 'r1',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: 'r1',
          ),
        ],
      );

      expect(found?.canFileWithoutChecking, isTrue);
    });

    test('a capture whose account could not be read is left alone', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 5)),
          account: kUnknownAccountId,
          reference: 'r1',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            account: kUnknownAccountId,
            reference: 'r1',
          ),
        ],
      );

      expect(found, isNull);
    });

    test('a cancelled row is not a charge anything can undo', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 5)),
          reference: 'r1',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: 'r1',
            status: 'cancelled',
          ),
        ],
      );

      expect(found, isNull);
    });

    test('a row already half of a transfer is left alone', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(minutes: 5)),
          reference: 'r1',
        ),
        ledger: [
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: 'r1',
            destination: _axis,
          ),
        ],
      );

      expect(found, isNull);
    });

    test('a shared reference beats a closer guess on the amount', () {
      final found = findReversal(
        leg: leg(
          amount: 28.19,
          type: 'Income',
          at: charged.add(const Duration(hours: 1)),
          reference: 'r1',
        ),
        ledger: [
          row(
            id: 'guess',
            amount: 28.19,
            type: 'Expense',
            at: charged.add(const Duration(minutes: 55)),
          ),
          row(
            id: 'charge',
            amount: 28.19,
            type: 'Expense',
            at: charged,
            reference: 'r1',
          ),
        ],
      );

      expect(found!.original.id, 'charge');
      expect(found.evidence, ReversalEvidence.sharedReference);
    });
  });

  group('sweeping rows recorded before this existed', () {
    test('three identical pairs make three pairs, not nine', () {
      final ledger = <TransactionModel>[];
      for (var i = 0; i < 3; i++) {
        final at = DateTime(2026, 10, 22 + i, 9);
        ledger
          ..add(row(
            id: 'charge$i',
            amount: 30,
            type: 'Expense',
            at: at,
            reference: 'ref$i',
          ))
          ..add(row(
            id: 'credit$i',
            amount: 30,
            type: 'Income',
            at: at.add(const Duration(minutes: 20)),
            reference: 'ref$i',
          ));
      }

      final pairs = reversalsIn(ledger);

      expect(pairs, hasLength(3));
      expect(
        pairs.map((p) => '${p.charge.id}/${p.credit.id}'),
        ['charge0/credit0', 'charge1/credit1', 'charge2/credit2'],
      );
    });

    test('one credit cannot undo two charges', () {
      final at = DateTime(2026, 10, 22, 9);
      final pairs = reversalsIn([
        row(id: 'a', amount: 30, type: 'Expense', at: at, reference: 'r'),
        row(
          id: 'b',
          amount: 30,
          type: 'Expense',
          at: at.add(const Duration(minutes: 1)),
          reference: 'r',
        ),
        row(
          id: 'back',
          amount: 30,
          type: 'Income',
          at: at.add(const Duration(minutes: 20)),
          reference: 'r',
        ),
      ]);

      expect(pairs, hasLength(1));
      expect(pairs.single.credit.id, 'back');
    });

    test('a credit posted before the charge is not its reversal', () {
      final at = DateTime(2026, 10, 22, 9);
      final pairs = reversalsIn([
        row(
          id: 'credit',
          amount: 30,
          type: 'Income',
          at: at,
          reference: 'r',
        ),
        row(
          id: 'charge',
          amount: 30,
          type: 'Expense',
          at: at.add(const Duration(minutes: 20)),
          reference: 'r',
        ),
      ]);

      expect(pairs, isEmpty);
    });

    test('a cancelled charge is not swept either', () {
      final at = DateTime(2026, 10, 22, 9);
      final pairs = reversalsIn([
        row(
          id: 'charge',
          amount: 30,
          type: 'Expense',
          at: at,
          reference: 'r',
          status: 'cancelled',
        ),
        row(
          id: 'back',
          amount: 30,
          type: 'Income',
          at: at.add(const Duration(minutes: 20)),
          reference: 'r',
        ),
      ]);

      expect(pairs, isEmpty);
    });

    test('ordinary spending is left alone', () {
      final at = DateTime(2026, 10, 22, 9);
      final pairs = reversalsIn([
        row(id: 'ride', amount: 36.65, type: 'Expense', at: at, reference: 'a'),
        row(
          id: 'salary',
          amount: 32588,
          type: 'Income',
          at: at,
          reference: 'b',
        ),
      ]);

      expect(pairs, isEmpty);
    });

    test('a weak match is swept only when asked for', () {
      final at = DateTime(2026, 10, 22, 9);
      final ledger = [
        row(id: 'charge', amount: 30, type: 'Expense', at: at),
        row(
          id: 'back',
          amount: 30,
          type: 'Income',
          at: at.add(const Duration(minutes: 20)),
        ),
      ];

      expect(reversalsIn(ledger), isEmpty);
      expect(reversalsIn(ledger, requireSharedReference: false), hasLength(1));
    });
  });

  group('what it does to the figures', () {
    test('a marked pair counts as neither spending nor earning', () {
      final at = DateTime(2026, 10, 22, 9);
      final charge = row(
        id: 'charge',
        amount: 33.24,
        type: 'Expense',
        at: at,
        isSelfTransfer: true,
      );
      final credit = row(
        id: 'back',
        amount: 33.24,
        type: 'Income',
        at: at.add(const Duration(minutes: 1)),
        isSelfTransfer: true,
      );

      expect(countsAsSpending(charge), isFalse);
      expect(countsAsEarning(credit), isFalse);
    });

    test('an unmarked pair is counted twice over, which is the bug', () {
      final at = DateTime(2026, 10, 22, 9);
      final charge = row(id: 'charge', amount: 33.24, type: 'Expense', at: at);
      final credit = row(
        id: 'back',
        amount: 33.24,
        type: 'Income',
        at: at.add(const Duration(minutes: 1)),
      );

      expect(countsAsSpending(charge), isTrue);
      expect(countsAsEarning(credit), isTrue);
    });
  });
}
