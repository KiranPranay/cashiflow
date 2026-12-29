import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/ai_redaction.dart';
import 'package:cashi_flow/domain/chat_grounding.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// The assistant may only say what the app worked out. These check that what it
/// is handed is both correct and bounded — a briefing that quietly carried a
/// reference number would put it in a transcript that gets backed up to Drive.
void main() {
  final asOf = DateTime(2026, 12, 29);

  final accounts = [
    AccountModel(
      id: 'hdfc',
      name: 'HDFC Savings',
      type: 'Bank',
      balance: 0,
      openingBalance: 50000,
    ),
    AccountModel(
      id: 'card',
      name: 'HDFC Millennia',
      type: 'Credit',
      balance: 0,
      creditLimit: 100000,
      openingBalance: 100000,
      statementDay: 20,
      dueDay: 5,
    ),
    AccountModel(
      id: 'theirs',
      name: 'Amazon Pay ICICI',
      type: 'Credit',
      balance: 0,
      creditLimit: 30000,
      openingBalance: 30000,
      heldBy: 'Nithin',
    ),
  ];

  final categories = [
    CategoryModel(id: 'food', name: 'food', type: 'Expense'),
    CategoryModel(id: 'salary', name: 'salary', type: 'Income'),
  ];

  TransactionModel tx(
    String id,
    String type,
    double amount,
    String account, {
    String? category,
    String? to,
    DateTime? on,
    String title = 'Payment',
    bool self = false,
    String? reference,
    String? raw,
  }) =>
      TransactionModel(
        id: id,
        amount: amount,
        timestamp: on ?? DateTime(2026, 12, 5),
        title: title,
        type: type,
        accountId: account,
        categoryId: category,
        destinationAccountId: to,
        isSelfTransfer: self,
        referenceNumber: reference,
        rawNotificationText: raw,
      );

  final transactions = [
    tx('a', 'Expense', 2000, 'hdfc',
        category: 'food',
        title: 'Swiggy order',
        on: DateTime(2026, 12, 5),
        reference: 'UPI/440931887722',
        raw: 'Rs.2000 debited from a/c XX4821 ref 440931887722'),
    tx('b', 'Income', 80000, 'hdfc',
        category: 'salary', on: DateTime(2026, 12, 1)),
    tx('c', 'Expense', 1500, 'card',
        category: 'food', title: 'Swiggy Instamart', on: DateTime(2026, 12, 7)),
    tx('d', 'Transfer', 1000, 'hdfc',
        to: 'card', title: 'Millennia bill', on: DateTime(2026, 12, 9)),
  ];

  final loans = [
    LoanModel(
      id: 'car',
      name: 'Car loan',
      lender: 'Kotak',
      principal: 500000,
      annualInterestRate: 11,
      emiAmount: 10871,
      tenureMonths: 60,
      startDate: DateTime(2026, 1, 5),
    ),
  ];

  FinancialSnapshot snap() => FinancialSnapshot(
        accounts: accounts,
        transactions: transactions,
        categories: categories,
        loans: loans,
        asOf: asOf,
      );

  group('the briefing carries the real figures', () {
    test('it states balances and what is owed', () {
      final facts = factsFor(snap(), 'how am I doing');
      // Worked by hand: bank opens at 50000, -2000 Swiggy, +80000 salary,
      // -1000 card bill = 127000.
      expect(facts.briefing, contains('- cash and bank: 127000.00'));
      expect(facts.briefing, contains('HDFC Savings: 127000.00'));
      // The card opened at its full limit, 1500 was spent on it and 1000 paid
      // back, so 500 is owed.
      expect(facts.briefing, contains('HDFC Millennia: 500.00 owed'));
      expect(facts.briefing,
          contains('- owed on credit cards, loans NOT included: 500.00'));
    });

    test('it names today, so a relative question has an anchor', () {
      expect(factsFor(snap(), 'anything').briefing,
          startsWith('TODAY: 2026-12-29'));
    });

    test('it says which queries it drew on', () {
      final facts = factsFor(snap(), 'how am I doing');
      expect(facts.queries, contains('get_account_balances'));
      expect(facts.queries, contains('get_credit_card_dues'));
      expect(facts.queries, contains('get_upcoming_emis'));
      expect(facts.queries, contains('get_monthly_expenses'));
    });

    test('it carries the months people compare', () {
      final facts = factsFor(snap(), 'how am I doing');
      expect(facts.briefing, contains('2026-12'));
      expect(facts.briefing, contains('2026-11'));
      expect(facts.briefing, contains('2026-10'));
    });

    test('an empty ledger does not produce a broken briefing', () {
      final empty = FinancialSnapshot(
        accounts: const [],
        transactions: const [],
        categories: const [],
        loans: const [],
        asOf: asOf,
      );
      final facts = factsFor(empty, 'what do I have');
      expect(facts.briefing, contains('TODAY'));
      expect(facts.briefing, contains('nothing recorded'));
    });
  });

  group('payments the question is about', () {
    test('a merchant named in the question brings back its payments', () {
      final facts = factsFor(snap(), 'how much have I spent on Swiggy');
      // In `matched`, not `briefing`: these ride with the question so the
      // figures stay byte-identical from turn to turn.
      expect(facts.matched, contains('may be what this question is about'));
      expect(facts.matched, contains('Swiggy order'));
      expect(facts.matched, contains('Swiggy Instamart'));
      expect(facts.briefing, isNot(contains('Swiggy')));
      expect(facts.matchedRows, 2);
      expect(facts.queries, contains('search_transactions'));
    });

    test('a question about nothing in particular quotes no payments', () {
      final facts = factsFor(snap(), 'how am I doing overall');
      expect(facts.matched, isEmpty);
      expect(facts.matchedRows, 0);
      expect(facts.queries, isNot(contains('search_transactions')));
    });

    test('money moved between accounts is labelled, not counted', () {
      // The trap: an assistant adding a card bill payment to a spending total
      // reports the same money twice.
      final facts = factsFor(snap(), 'what was the Millennia bill');
      expect(facts.matched, contains('Millennia bill'));
      expect(facts.matched, contains('not spending'));
    });

    test('a question with only stop words matches nothing', () {
      expect(transactionsMatching(snap(), 'what is the'), isEmpty);
    });
  });

  group('what the briefing must never carry', () {
    test('no reference numbers, raw notification text or secrets', () {
      // Same allowlist the exports obey. A transcript is backed up and may go
      // to Drive, so this is the same risk with a longer tail.
      final facts = factsFor(snap(), 'Swiggy Millennia salary everything');
      // Both halves, because both are sent.
      for (final banned in kNeverExported) {
        expect(facts.whole, isNot(contains(banned)),
            reason: '$banned reached the prompt');
      }
      expect(facts.whole, isNot(contains('440931887722')));
      expect(facts.whole, isNot(contains('XX4821')));
      expect(facts.whole, isNot(contains('debited from a/c')));
    });

    test('no long digit runs that could be an account or card number', () {
      // Amounts are excluded first, and only amounts: every figure this
      // renders goes through the same two-decimal formatter, so a bare run of
      // digits with no decimal point is not money and has no business here.
      // Six figures of net worth is ordinary; a six-digit reference is not.
      final stripped = factsFor(snap(), 'Swiggy Millennia')
          .whole
          .replaceAll(RegExp(r'-?\d+\.\d{2}'), '<amount>')
          .replaceAll(RegExp(r'\d{4}-\d{2}-\d{2}'), '<date>');
      for (final match in RegExp(r'\d{6,}').allMatches(stripped)) {
        fail('a ${match.group(0)!.length}-digit run reached the prompt: '
            '${match.group(0)}');
      }
    });

    test('a withheld holder name is not in the briefing', () {
      final named = factsFor(snap(), 'whose cards', names: AiNamePolicy.named);
      final anon =
          factsFor(snap(), 'whose cards', names: AiNamePolicy.anonymous);
      expect(named.briefing, contains('Amazon Pay ICICI'));
      expect(anon.briefing, isNot(contains('Nithin')));
    });
  });

  group('the instructions given with the figures', () {
    test('they forbid inventing a figure', () {
      final prompt = systemPromptFor(factsFor(snap(), 'anything'));
      expect(prompt.toLowerCase(), contains('never invent'));
      expect(prompt.toLowerCase(), contains('do not have it'));
    });

    test('they explain what a card balance means', () {
      // Without this the model reads 98500 of available credit as savings.
      final prompt = systemPromptFor(factsFor(snap(), 'anything'));
      expect(prompt, contains('credit still available'));
    });

    test('the figures are inside the prompt', () {
      final facts = factsFor(snap(), 'anything');
      expect(systemPromptFor(facts), contains(facts.briefing));
    });
  });

  group('how much of the conversation goes back', () {
    ChatMessageModel turn(String text, {int day = 1, String role = 'user'}) =>
        ChatMessageModel.of(
          id: '$day-$text',
          threadId: 't',
          role: role,
          text: text,
          at: DateTime(2026, 12, day),
        );

    test('recent turns are kept oldest first', () {
      final kept = recentForPrompt([
        turn('one', day: 1),
        turn('two', day: 2),
        turn('three', day: 3),
      ]);
      expect(kept.map((t) => t.text), ['one', 'two', 'three']);
    });

    test('an over-long transcript is trimmed from the front', () {
      final many = [
        for (var i = 1; i <= 40; i++) turn('message ${'x' * 200} $i', day: i)
      ];
      final kept = recentForPrompt(many, budget: 1000);
      expect(kept.length, lessThan(40));
      // The newest survives; that is the one the question follows on from.
      expect(kept.last.text, contains('40'));
    });

    test('one enormous turn is still sent rather than nothing', () {
      final kept = recentForPrompt([turn('y' * 9000)], budget: 100);
      expect(kept, hasLength(1));
    });

    test('nothing relevant earlier produces no recalled section', () {
      final older = [turn('my EMI is on the fourth', day: 1)];
      expect(recalledNote(older, 'photosynthesis in ferns'), '');
    });

    test('a relevant earlier turn comes back attributed', () {
      final older = [
        turn('November groceries came to 4200', day: 1, role: 'assistant'),
      ];
      final note = recalledNote(older, 'what were the groceries again');
      expect(note, contains('You answered'));
      expect(note, contains('4200'));
    });
  });

  group('the briefing has to fit in a prompt somebody waits for', () {
    // Measured on the real ledger before this was trimmed: fifteen accounts,
    // six loans and three months of category breakdowns made 1370 tokens, and
    // Tara Core spent 44 seconds on the prompt before emitting a word — then
    // the phone's low-memory killer took the engine down mid-prefill. Prefill
    // is paid per token of prompt, so the size of this string is the wait.
    FinancialSnapshot crowded() {
      final many = <AccountModel>[
        for (var i = 0; i < 9; i++)
          AccountModel(
            id: 'card$i',
            name: 'Credit Card Number $i',
            type: 'Credit',
            balance: 0,
            creditLimit: 50000,
            openingBalance: 20000,
            statementDay: 10,
            dueDay: 28,
          ),
        for (var i = 0; i < 6; i++)
          AccountModel(
            id: 'bank$i',
            name: 'Some Bank Account $i',
            type: 'Bank',
            balance: 0,
            openingBalance: 4000.0 * i,
          ),
      ];
      return FinancialSnapshot(
        accounts: many,
        transactions: [
          for (var i = 0; i < 400; i++)
            tx('t$i', 'Expense', 100 + i.toDouble(), 'bank1',
                category: 'food',
                title: 'Merchant number $i',
                on: DateTime(2026, 12 - (i % 3), 1 + (i % 27))),
        ],
        categories: categories,
        loans: [
          for (var i = 0; i < 6; i++)
            LoanModel(
              id: 'loan$i',
              name: 'Loan number $i',
              lender: 'Lender $i',
              principal: 500000,
              annualInterestRate: 11,
              emiAmount: 10871,
              tenureMonths: 60,
              startDate: DateTime(2026, 1, 5),
            ),
        ],
        asOf: asOf,
      );
    }

    test('a crowded ledger still makes a small briefing', () {
      final briefing = factsFor(crowded(), 'how am I doing').briefing;
      // Roughly four characters to a token. 2400 characters is about 600
      // tokens, which is the most that is worth waiting through here.
      expect(briefing.length, lessThan(2400),
          reason: 'briefing is ${briefing.length} characters:\n$briefing');
    });

    test('a crowded ledger with a matching question is still small', () {
      final briefing =
          factsFor(crowded(), 'what did I pay Merchant number 7').briefing;
      expect(briefing.length, lessThan(2800),
          reason: 'briefing is ${briefing.length} characters');
    });

    test('accounts sitting at zero are left out, and counted instead', () {
      final briefing = factsFor(
        FinancialSnapshot(
          accounts: [
            AccountModel(
                id: 'a', name: 'Has Money', type: 'Bank',
                balance: 0, openingBalance: 500),
            AccountModel(
                id: 'b', name: 'Empty One', type: 'Bank',
                balance: 0, openingBalance: 0),
          ],
          transactions: const [],
          categories: const [],
          loans: const [],
          asOf: asOf,
        ),
        'what do I have',
      ).briefing;
      expect(briefing, contains('Has Money'));
      expect(briefing, isNot(contains('Empty One')));
      expect(briefing, contains('plus 1 more at exactly zero, not listed'));
    });

    test('it tells the model to say so rather than guess at the rest', () {
      // The cost of trimming: things genuinely are missing now, and the model
      // has to know that absence is not zero.
      expect(factsFor(crowded(), 'anything').briefing,
          contains('still in the app'));
    });

    test('the totals are never trimmed away', () {
      // Whatever else goes, these answer the most questions per character.
      final briefing = factsFor(crowded(), 'anything').briefing;
      expect(briefing, contains('cash and bank:'));
      expect(briefing, contains('owed on credit cards'));
    });
  });

  group('a payment is only quoted when the question names something', () {
    // Found on the real ledger: "How much do I owe on my cards?" pulled in
    // DISTRICT MOVIES, "explore card offers" and four Amazon Cashback rows,
    // on the word "card" and a few shared letters. Every one of them cost
    // prompt budget and gave the model something irrelevant to answer from.
    test('a question made only of finance words quotes nothing', () {
      for (final q in [
        'how much do I owe on my cards',
        'what is my total spending',
        'how much money is in my accounts',
        'what payments are due',
      ]) {
        expect(transactionsMatching(snap(), q), isEmpty,
            reason: '"$q" should not pull individual payments');
      }
    });

    test('a question naming a merchant still quotes its payments', () {
      final rows = transactionsMatching(snap(), 'how much at Swiggy');
      expect(rows, hasLength(2));
      expect(
        rows.map((r) => r['title']),
        everyElement(contains(RegExp('swiggy', caseSensitive: false))),
      );
    });

    test('an ending on a word does not stop it matching', () {
      // grocery/groceries, swiggy/swiggys, spend/spending.
      expect(distinctiveWords('groceries'), contains('groceries'));
      expect(
        transactionsMatching(snap(), 'my Swiggys order'),
        isNotEmpty,
      );
    });

    test('finance vocabulary is not treated as distinguishing', () {
      expect(distinctiveWords('how much did I spend on my credit card'), isEmpty);
      expect(distinctiveWords('what did I pay Swiggy'), contains('swiggy'));
    });

    test('short words are not distinguishing either', () {
      // Three letters match too much. "ola" is a real loss and an accepted one.
      expect(distinctiveWords('was it ola or uber'), {'uber'});
    });
  });

  group('a list is shown whole or not at all', () {
    // The real failure: shown eight accounts and "and 4 more, in the app", the
    // model finished the list itself — asked what was owed on the cards it
    // reported "Kotak Mahindra Credit Card (26,996)", a real card with an
    // invented figure, for one of the four it had never been shown.
    FinancialSnapshot withAccounts(int n) => FinancialSnapshot(
          accounts: [
            for (var i = 0; i < n; i++)
              AccountModel(
                id: 'a$i',
                name: 'Account Number $i',
                type: 'Bank',
                balance: 0,
                openingBalance: 1000.0 + i,
              ),
          ],
          transactions: const [],
          categories: const [],
          loans: const [],
          asOf: asOf,
        );

    test('a list that fits says so, and names every one', () {
      final briefing = factsFor(withAccounts(5), 'what do I have').briefing;
      expect(briefing, contains('none are missing'));
      for (var i = 0; i < 5; i++) {
        expect(briefing, contains('Account Number $i'));
      }
    });

    test('a list too long to show is dropped whole, not cut short', () {
      final briefing =
          factsFor(withAccounts(kChatMaxAccountLines + 4), 'what do I have')
              .briefing;
      expect(briefing, contains('too many to list here'));
      // The thing that must not happen: some named and the rest implied.
      expect(briefing, isNot(contains('Account Number 0')));
      expect(briefing, isNot(contains('more, in the app')));
    });

    test('the totals are still there when the list is dropped', () {
      final briefing =
          factsFor(withAccounts(kChatMaxAccountLines + 4), 'what do I have')
              .briefing;
      expect(briefing, contains('cash and bank:'));
      expect(briefing, contains('The totals above are complete'));
    });

    test('card debt is distinguished from loan debt in words', () {
      // The model read "owed on all cards" as covering the loans and said so.
      final briefing = factsFor(snap(), 'what do I owe').briefing;
      expect(briefing, contains('loans NOT included'));
    });

    test('the model is told not to name what it was not given', () {
      final prompt = systemPromptFor(factsFor(snap(), 'anything'));
      expect(prompt, contains('Never name an account or card that does not'));
      expect(prompt, contains('Do not complete a list that is not there'));
    });
  });

  group('the figures do not change from question to question', () {
    // Tara Core reports "KV prefix reuse: N of M prompt tokens already
    // resident". On the first build it was 1 of 1030, because the payments
    // matching the question sat in the system turn — so no two turns shared a
    // prefix and every turn paid full prefill, 52 seconds of it. Everything
    // that varies per question belongs with the question.
    test('two different questions get the same figures, byte for byte', () {
      final a = factsFor(snap(), 'how much have I spent on Swiggy');
      final b = factsFor(snap(), 'what falls due next month');
      expect(a.briefing, b.briefing);
    });

    test('the system prompt is identical too', () {
      final a = systemPromptFor(factsFor(snap(), 'Swiggy please'));
      final b = systemPromptFor(factsFor(snap(), 'Millennia please'));
      expect(a, b);
    });

    test('the matching rows still differ, since they are the variable part',
        () {
      expect(
        factsFor(snap(), 'Swiggy').matched,
        isNot(factsFor(snap(), 'Millennia').matched),
      );
    });
  });
}
