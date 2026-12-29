import 'package:cashi_flow/domain/chat_memory.dart';
import 'package:flutter_test/flutter_test.dart';

class _Turn implements Recallable {
  final String text;
  @override
  final List<double> vector;
  @override
  final DateTime at;

  _Turn(this.text, {DateTime? at})
      : vector = embed(text),
        at = at ?? DateTime(2026, 1, 1);

  @override
  String toString() => text;
}

void main() {
  group('a vector stands for what was said', () {
    test('the same text always gives the same vector', () {
      // Stored vectors outlive the process that made them, so an unstable hash
      // would quietly stop old turns matching anything.
      expect(embed('how much on groceries'), embed('how much on groceries'));
    });

    test('a vector is unit length, so comparing is a dot product', () {
      final v = embed('what did I spend on fuel in November');
      final sum = v.fold<double>(0, (s, x) => s + x * x);
      expect(sum, closeTo(1.0, 1e-9));
    });

    test('text with nothing but stop words does not divide by zero', () {
      final v = embed('what is the');
      expect(v.every((x) => x == 0), isTrue);
      expect(similarity(v, embed('groceries')), 0);
    });

    test('an empty message is handled', () {
      expect(embed('').length, kEmbeddingDimensions);
      expect(embed('   ').every((x) => x == 0), isTrue);
    });

    test('a vector from an older build is ignored, not fatal', () {
      expect(similarity(const [1, 0, 0], const [1, 0]), 0);
    });
  });

  group('what it can and cannot connect', () {
    test('it connects wording that overlaps', () {
      final score = similarity(
        embed('how much did I spend on groceries'),
        embed('grocery spending last month'),
      );
      // Shared words and shared word fragments: "grocer", "spend"/"spending".
      expect(score, greaterThan(kRecallFloor));
    });

    test('it survives a different ending on the same word', () {
      expect(
        similarity(embed('card payment'), embed('payments on cards')),
        greaterThan(kRecallFloor),
      );
    });

    test('it does NOT connect meaning without shared wording', () {
      // Stated as a test because it is the limitation of this approach, and a
      // future reader should find it written down rather than discover it.
      // A sentence-embedding model would score these highly; this cannot.
      final score = similarity(
        embed('how much did I burn through on food'),
        embed('grocery spending'),
      );
      expect(score, lessThan(kRecallFloor));
    });

    test('unrelated sentences stay below the floor', () {
      final score = similarity(
        embed('when is my next EMI due'),
        embed('how much cashback did the Axis card give'),
      );
      expect(score, lessThan(kRecallFloor));
    });
  });

  group('recall picks the turns worth re-reading', () {
    final turns = [
      _Turn('you said November groceries came to 4200',
          at: DateTime(2026, 12, 1)),
      _Turn('my next EMI is on the fourth', at: DateTime(2026, 12, 2)),
      _Turn('the Axis card statement closed on the 18th',
          at: DateTime(2026, 12, 3)),
      _Turn('grocery spending in October was lower',
          at: DateTime(2026, 12, 4)),
    ];

    test('it finds the turns that share wording with the question', () {
      final hits = recall(embed('what were my groceries again'), turns);
      expect(hits, isNotEmpty);
      expect(
        hits.map((h) => h.item.text),
        everyElement(contains(RegExp('grocer', caseSensitive: false))),
      );
    });

    test('it returns them strongest first', () {
      final hits = recall(embed('grocery spending'), turns, floor: 0);
      final scores = hits.map((h) => h.score).toList();
      expect(scores, orderedEquals(List.of(scores)..sort((a, b) => b.compareTo(a))));
    });

    test('it honours the limit', () {
      expect(recall(embed('grocery'), turns, limit: 1, floor: 0).length, 1);
    });

    test('nothing relevant returns nothing, rather than the nearest thing', () {
      // The failure to avoid: an unrelated turn pulled into the prompt because
      // it was the least unrelated, and the model answering that instead.
      expect(recall(embed('photosynthesis in ferns'), turns), isEmpty);
    });

    test('a tie is broken by recency', () {
      final same = [
        _Turn('cashback on the card', at: DateTime(2026, 1, 1)),
        _Turn('cashback on the card', at: DateTime(2026, 6, 1)),
      ];
      final hits = recall(embed('cashback on the card'), same, limit: 1);
      expect(hits.single.item.at, DateTime(2026, 6, 1));
    });

    test('it can be told to skip turns', () {
      // The question just asked is in the box by the time this runs, and
      // retrieving it would feed the model its own question as context.
      final hits = recall(
        embed('grocery spending'),
        turns,
        floor: 0,
        where: (t) => !t.text.contains('October'),
      );
      expect(hits.map((h) => h.item.text), isNot(contains(contains('October'))));
    });
  });
}
