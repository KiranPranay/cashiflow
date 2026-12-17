import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/providers/last_scan_provider.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/repositories/transaction_repository.dart';
import 'package:cashi_flow/domain/review_reasons.dart';
import 'package:cashi_flow/presentation/inbox/inbox_screen.dart';
import 'package:cashi_flow/presentation/shared/source_text_view.dart';

/// Just enough of the ledger to drive the screen: the rows it lists, and a
/// record of what the screen wrote back.
class _FakeRepo implements TransactionRepository {
  _FakeRepo(this._rows);

  List<TransactionModel> _rows;
  final _out = StreamController<List<TransactionModel>>.broadcast();

  /// Every write the screen made, in order, so a test can assert on the status
  /// it chose rather than on the wording of a snackbar.
  final List<TransactionModel> written = [];

  @override
  Stream<List<TransactionModel>> watchTransactions() =>
      Stream.value(_rows).asyncExpand((first) async* {
        yield first;
        yield* _out.stream;
      });

  @override
  Future<void> updateTransaction(TransactionModel transaction) async {
    written.add(transaction);
    _rows = [
      for (final r in _rows) if (r.id == transaction.id) transaction else r,
    ];
    _out.add(_rows);
  }

  @override
  Future<void> addTransaction(TransactionModel transaction) async {}
  @override
  Future<void> clearTransactions() async {}
  @override
  Future<void> deleteTransaction(String id) async {}
  @override
  Future<List<TransactionModel>> getAllTransactions() async => _rows;
  @override
  Future<TransactionModel?> findByReferenceNumber(String refNo) async => null;
  @override
  Future<TransactionModel?> findPendingByAmount(double amount,
          {Duration window = const Duration(minutes: 5)}) async =>
      null;
}

TransactionModel _tx({
  double amount = 500,
  String type = 'Expense',
  String status = 'needs_review',
  String title = 'SWIGGY',
  String accountId = 'acc_kotak',
  String? categoryId = 'cat_food',
  String? raw = 'Sent Rs.500.00 from Kotak Bank A/c X0000 to SWIGGY',
  bool isSelfTransfer = false,
  bool categoryGuessed = false,
  String? destinationAccountId,
}) =>
    TransactionModel(
      id: 'tx-$title-$amount',
      amount: amount,
      timestamp: DateTime(2026, 12, 9, 14, 32),
      title: title,
      type: type,
      accountId: accountId,
      categoryId: categoryId,
      destinationAccountId: destinationAccountId,
      status: status,
      rawNotificationText: raw,
      isSelfTransfer: isSelfTransfer,
      categoryGuessed: categoryGuessed,
    );

void main() {
  group('why a capture needs checking', () {
    test('a complete capture has nothing unresolved', () {
      expect(reviewReasonsFor(_tx()), isEmpty);
      expect(canAcceptAsIs(_tx()), isTrue);
      expect(reviewHeadlineFor(_tx()), contains('Nothing looks wrong'));
    });

    test('an unplaced account blocks filing, because no balance can move', () {
      final tx = _tx(accountId: kUnknownAccountId);
      final reasons = reviewReasonsFor(tx);
      expect(reasons.any((r) => r.blocking), isTrue);
      expect(reasons.first.summary, contains('did not name an account'));
      expect(canAcceptAsIs(tx), isFalse);
    });

    test('an unplaced category blocks an expense', () {
      final tx = _tx(categoryId: kUnknownCategoryId);
      expect(canAcceptAsIs(tx), isFalse);
      expect(reviewReasonsFor(tx).map((r) => r.summary),
          contains(contains('what this was for')));
    });

    test('a transfer needs no category, so none is missing', () {
      final tx = _tx(
          type: 'Transfer',
          categoryId: kUnknownCategoryId,
          destinationAccountId: 'acc_axis',
          isSelfTransfer: true);
      expect(canAcceptAsIs(tx), isTrue);
    });

    test('a guessed category is worth confirming but blocks nothing', () {
      final tx = _tx(categoryGuessed: true);
      final reasons = reviewReasonsFor(tx);
      expect(reasons.single.blocking, isFalse);
      expect(reasons.single.summary, contains('a guess'));
      expect(canAcceptAsIs(tx), isTrue);
      expect(reviewHeadlineFor(tx), contains('Worth a glance'));
    });

    test('an unread payee is mentioned without blocking', () {
      final tx = _tx(title: kUnknownPayeeTitle);
      expect(reviewReasonsFor(tx).single.blocking, isFalse);
      expect(canAcceptAsIs(tx), isTrue);
    });

    test('a matched self transfer asks to be glanced at', () {
      final tx = _tx(
          type: 'Transfer',
          categoryId: null,
          destinationAccountId: 'acc_axis',
          isSelfTransfer: true);
      expect(reviewReasonsFor(tx).single.summary,
          contains('Two notifications were matched'));
    });

    test('the headline counts what is actually missing', () {
      expect(
          reviewHeadlineFor(
              _tx(accountId: kUnknownAccountId, categoryId: kUnknownCategoryId)),
          '2 things are missing before this can be filed.');
      expect(reviewHeadlineFor(_tx(accountId: kUnknownAccountId)),
          'One thing is missing before this can be filed.');
    });
  });

  group('the notification on screen', () {
    Future<void> pump(WidgetTester tester, String text,
        {bool dense = false}) async {
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          // Scrolling, as both the inbox list and the editor dialog are: a
          // long message is meant to grow the page, not be squeezed.
          body: SingleChildScrollView(
            child: SizedBox(
              width: 360,
              child: SourceTextView(text: text, dense: dense),
            ),
          ),
        ),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the message verbatim', (tester) async {
      const text = 'Sent Rs.66.43 from Kotak Bank A/c X9198 to K459 KFC '
          'MOOSAPET on 29-08-26. UPI Ref 624161632089.';
      await pump(tester, text);
      expect(find.text('What the notification said'), findsOneWidget);
      // Selectable, so a reference number can be copied out of it.
      expect(find.byType(SelectableText), findsOneWidget);
      final shown = tester.widget<SelectableText>(find.byType(SelectableText));
      expect(shown.data, text);
    });

    testWidgets('a long message can be opened out and closed again',
        (tester) async {
      await pump(
          tester,
          'Dear Customer, your Kotak Bank A/c X9198 has been debited for '
          'Rs.1,249.00 on 09-12-26 towards AMAZON PAY INDIA. Not you? Call '
          '1800 266 2666 to report it. UPI Ref 632089624161.');
      expect(find.text('Show the whole message'), findsOneWidget);

      await tester.tap(find.text('Show the whole message'));
      await tester.pumpAndSettle();
      expect(find.text('Show less'), findsOneWidget);

      await tester.tap(find.text('Show less'));
      await tester.pumpAndSettle();
      expect(find.text('Show the whole message'), findsOneWidget);
    });

    testWidgets('it works inside a dialog, which measures its own content',
        (tester) async {
      // An AlertDialog asks its content for an intrinsic height. Measuring the
      // message with a LayoutBuilder could not answer that, and the dialog
      // opened to nothing on a frozen screen. Nothing about showing a
      // notification should decide where it may be put.
      // A phone, not the test harness's 800px slate: the message has to be
      // long enough for the width it is actually read at.
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => showDialog(
                context: context,
                builder: (_) => const AlertDialog(
                  title: Text('Review Payment'),
                  content: SingleChildScrollView(
                    child: SourceTextView(
                      text: 'Dear Customer, your Kotak Bank A/c X9198 has '
                          'been debited for Rs.1,249.00 on 09-12-26 towards '
                          'AMAZON PAY INDIA. Not you? Call 1800 266 2666 to '
                          'report it. UPI Ref 632089624161.',
                    ),
                  ),
                ),
              ),
              child: const Text('open'),
            ),
          ),
        ),
      ));
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(find.text('Review Payment'), findsOneWidget);
      expect(find.text('Show the whole message'), findsOneWidget);
      await tester.tap(find.text('Show the whole message'));
      await tester.pumpAndSettle();
      expect(find.text('Show less'), findsOneWidget);
    });

    testWidgets('a long message is the same height on its first frame as on '
        'its second', (tester) async {
      // Otherwise a list of these fights the user: each card draws its whole
      // message, then shrinks a frame later, and everything below it moves.
      // Scrolling up through the inbox shoved the page back down each time a
      // card came into view.
      tester.view.physicalSize = const Size(400, 900);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      const long = 'Dear Customer, your Kotak Bank A/c X9198 has been debited '
          'for Rs.1,249.00 on 09-12-26 towards AMAZON PAY INDIA. Not you? '
          'Call 1800 266 2666 to report it. UPI Ref 632089624161.';

      await tester.pumpWidget(const MaterialApp(
        home: Scaffold(
          body: SingleChildScrollView(child: SourceTextView(text: long)),
        ),
      ));
      final first = tester.getSize(find.byType(SelectableText)).height;
      await tester.pumpAndSettle();
      final settled = tester.getSize(find.byType(SelectableText)).height;

      expect(settled, first);
      expect(find.text('Show the whole message'), findsOneWidget,
          reason: 'it does overflow — this is not a short message passing');
    });

    testWidgets('a short message offers nothing to expand', (tester) async {
      await pump(tester, 'Rs.50 debited.');
      expect(find.text('Show the whole message'), findsNothing);
    });

    testWidgets('an empty message draws nothing at all', (tester) async {
      await pump(tester, '   ');
      expect(find.byType(SelectableText), findsNothing);
      expect(find.text('What the notification said'), findsNothing);
    });

    testWidgets('a dense one drops the copy button but keeps the text',
        (tester) async {
      await pump(tester, 'Rs.50 debited from A/c X0000.', dense: true);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(find.byTooltip('Copy the message'), findsNothing);
    });
  });

  group('the review inbox', () {
    Future<_FakeRepo> pumpInbox(
        WidgetTester tester, List<TransactionModel> rows) async {
      tester.view.physicalSize = const Size(1200, 2400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final repo = _FakeRepo(rows);
      await tester.pumpWidget(ProviderScope(
        overrides: [
          transactionRepositoryProvider.overrideWithValue(repo),
          // The "last scanned" label ticks every 30s in the app; a test has no
          // use for a clock that outlives it.
          clockTickProvider.overrideWith((ref) => const Stream.empty()),
        ],
        child: const MaterialApp(home: InboxScreen()),
      ));
      await tester.pumpAndSettle();
      return repo;
    }

    testWidgets('puts the notification on the card, not behind a tap',
        (tester) async {
      await pumpInbox(tester, [_tx()]);
      expect(find.text('Sent Rs.500.00 from Kotak Bank A/c X0000 to SWIGGY'),
          findsOneWidget);
    });

    testWidgets('a complete capture can be filed without opening a form',
        (tester) async {
      final repo = await pumpInbox(tester, [_tx()]);
      await tester.tap(find.text('Looks right'));
      await tester.pumpAndSettle();
      expect(repo.written.single.status, 'success');
    });

    testWidgets('an incomplete one is not offered a one-tap accept',
        (tester) async {
      await pumpInbox(tester, [_tx(accountId: kUnknownAccountId)]);
      expect(find.text('Looks right'), findsNothing);
      expect(find.text('Fill in the rest'), findsOneWidget);
      expect(find.textContaining('did not name an account'), findsOneWidget);
    });

    testWidgets('a promotion is cancelled, not deleted, so it cannot return',
        (tester) async {
      final repo = await pumpInbox(tester, [_tx(title: 'SALE 50% OFF')]);
      await tester.tap(find.text('Not a payment'));
      await tester.pumpAndSettle();
      expect(repo.written.single.status, 'cancelled');
    });

    testWidgets('a hand-entered row says so instead of showing nothing',
        (tester) async {
      await pumpInbox(tester, [_tx(raw: null)]);
      expect(find.textContaining('there is no notification'), findsOneWidget);
    });

    testWidgets('tapping the card opens it to be finished off', (tester) async {
      await pumpInbox(tester, [_tx(accountId: kUnknownAccountId)]);
      await tester.tap(find.text('SWIGGY'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Review Payment'), findsOneWidget);
    });

    testWidgets('an empty inbox says so', (tester) async {
      await pumpInbox(tester, [_tx(status: 'success')]);
      expect(find.text('All done!'), findsOneWidget);
    });

    testWidgets('lists the newest capture first', (tester) async {
      final older = _tx(title: 'OLDER', amount: 100);
      final newer = _tx(title: 'NEWER', amount: 200).copyWith(
          timestamp: DateTime(2026, 12, 9, 18, 5));
      await pumpInbox(tester, [older, newer]);
      expect(tester.getTopLeft(find.text('NEWER')).dy,
          lessThan(tester.getTopLeft(find.text('OLDER')).dy));
    });
  });
}
