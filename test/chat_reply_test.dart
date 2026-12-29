import 'package:cashi_flow/domain/chat_reply.dart';
import 'package:flutter_test/flutter_test.dart';

/// Taken from the first real reply on the phone, which arrived as
/// "<think></think>" followed by "You are owed a total of **₹312,080.10**" —
/// the model's working and its Markdown, both shown to the reader verbatim.
void main() {
  group('the model working is not the answer', () {
    test('a closed think block is removed', () {
      expect(
        visibleAnswer('<think>\n\n</think>\n\nYou are owed 312080.10.'),
        'You are owed 312080.10.',
      );
    });

    test('a block with reasoning in it is removed whole', () {
      expect(
        visibleAnswer('<think>The user asks about cards. The total is '
            '312080.10 so I will say that.</think>You owe 312080.10.'),
        'You owe 312080.10.',
      );
    });

    test('a block still open shows nothing yet', () {
      // Mid-stream. The screen keeps saying it is thinking, which is true.
      expect(visibleAnswer('<think>Let me work out the'), '');
    });

    test('text before an open block is kept', () {
      expect(visibleAnswer('One moment. <think>hmm'), 'One moment.');
    });

    test('more than one block is handled', () {
      expect(
        visibleAnswer('<think>a</think>First. <think>b</think>Second.'),
        'First. Second.',
      );
    });

    test('a stray closing tag does not survive', () {
      expect(visibleAnswer('</think>The answer.'), 'The answer.');
    });

    test('an answer with no working is untouched', () {
      expect(visibleAnswer('You owe 312080.10.'), 'You owe 312080.10.');
    });

    test('the word think in a sentence is not a tag', () {
      expect(
        visibleAnswer('I think you owe 312080.10.'),
        'I think you owe 312080.10.',
      );
    });
  });

  group('markdown is stripped, not shown', () {
    test('bold loses its asterisks and keeps its text', () {
      expect(stripMarkdown('a total of **312,080.10** across'),
          'a total of 312,080.10 across');
    });

    test('italics too', () {
      expect(stripMarkdown('*Note:* this is partial'), 'Note: this is partial');
    });

    test('both at once', () {
      expect(stripMarkdown('***urgent***'), 'urgent');
    });

    test('underscores used for bold', () {
      expect(stripMarkdown('__312080__'), '312080');
    });

    test('headings lose their hashes', () {
      expect(stripMarkdown('## Summary\nYou owe'), 'Summary\nYou owe');
    });

    test('list markers become bullets', () {
      expect(stripMarkdown('- Axis 34889\n- ICICI 34635'),
          '• Axis 34889\n• ICICI 34635');
    });

    test('a lone asterisk is left alone', () {
      // Multiplication, footnote markers, and anything else that is not
      // emphasis. Stripping these would change what a sentence says.
      expect(stripMarkdown('2 * 3 = 6'), '2 * 3 = 6');
    });

    test('an amount keeps its own punctuation', () {
      expect(stripMarkdown('**₹312,080.10**'), '₹312,080.10');
    });

    test('the long run of blank lines a reasoning model leaves is closed up',
        () {
      expect(stripMarkdown('One.\n\n\n\n\nTwo.'), 'One.\n\nTwo.');
    });
  });
}
