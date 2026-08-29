import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/presentation/shared/confirm_delete.dart';

/// Every destructive action in the app routes through these, so the guarantees
/// they make — ask first, and offer a way back — are worth pinning down.
void main() {
  Widget host(void Function(BuildContext) onTap) => MaterialApp(
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () => onTap(context),
              child: const Text('go'),
            ),
          ),
        ),
      );

  group('confirmDelete', () {
    testWidgets('nothing happens until the user agrees', (tester) async {
      bool? answer;
      await tester.pumpWidget(host((c) async {
        answer = await confirmDelete(c, title: 'Delete it?', message: 'Gone for good.');
      }));

      await tester.tap(find.text('go'));
      await tester.pump();
      expect(find.text('Delete it?'), findsOneWidget);
      expect(find.text('Gone for good.'), findsOneWidget);

      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(answer, isFalse);
    });

    testWidgets('returns true when confirmed', (tester) async {
      bool? answer;
      await tester.pumpWidget(host((c) async {
        answer = await confirmDelete(c, title: 'Delete it?', message: 'Gone for good.');
      }));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      expect(answer, isTrue);
    });

    testWidgets('says so when something cannot be undone', (tester) async {
      await tester.pumpWidget(host((c) =>
          confirmDelete(c, title: 'T', message: 'M', permanent: true)));
      await tester.tap(find.text('go'));
      await tester.pump();
      expect(find.text('This one cannot be undone.'), findsOneWidget);
    });
  });

  group('confirmAndDelete', () {
    testWidgets('declining leaves the data alone', (tester) async {
      var deleted = false;
      await tester.pumpWidget(host((c) => confirmAndDelete(
            c,
            title: 'Delete it?',
            message: 'M',
            undoMessage: 'Deleted.',
            onDelete: () async => deleted = true,
            onUndo: () async {},
          )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.tap(find.text('Keep it'));
      await tester.pumpAndSettle();
      expect(deleted, isFalse);
    });

    testWidgets('confirming deletes and offers a countdown to undo',
        (tester) async {
      var deleted = false;
      var restored = false;
      await tester.pumpWidget(host((c) => confirmAndDelete(
            c,
            title: 'Delete it?',
            message: 'M',
            undoMessage: 'Deleted "Coffee".',
            onDelete: () async => deleted = true,
            onUndo: () async => restored = true,
          )));

      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump();
      expect(deleted, isTrue);

      // The undo bar shows what happened and how long is left.
      expect(find.text('Deleted "Coffee".'), findsOneWidget);
      expect(find.text('Undo'), findsOneWidget);
      expect(find.text('${kUndoWindow.inSeconds}'), findsOneWidget);

      // The counter ticks down.
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('${kUndoWindow.inSeconds - 1}'), findsOneWidget);

      await tester.tap(find.text('Undo'));
      await tester.pump();
      expect(restored, isTrue);

      await tester.pumpAndSettle();
    });

    testWidgets('letting the window lapse keeps the deletion', (tester) async {
      var restored = false;
      await tester.pumpWidget(host((c) => confirmAndDelete(
            c,
            title: 'Delete it?',
            message: 'M',
            undoMessage: 'Deleted.',
            onDelete: () async {},
            onUndo: () async => restored = true,
            window: const Duration(seconds: 2),
          )));
      await tester.tap(find.text('go'));
      await tester.pump();
      await tester.tap(find.text('Delete'));
      await tester.pump();
      await tester.pump();

      // The counter runs down to zero...
      expect(find.text('2'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('1'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('0'), findsOneWidget);

      // ...and nothing is put back unless Undo was actually tapped.
      expect(restored, isFalse);
      await tester.pumpAndSettle();
    });
  });
}
