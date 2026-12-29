import 'package:flutter_test/flutter_test.dart';

import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/shared_limits.dart';

/// The figures an assistant is handed have to be the figures on the screen.
///
/// Every number here is also worked out by hand in the test, not only compared
/// against the function that produced it — a query that agreed with itself and
/// with nothing else would pass a tautology and ship a wrong answer.
void main() {
  final asOf = DateTime(2026, 12, 29);

  AccountModel bank() => AccountModel(
        id: 'hdfc',
        name: 'HDFC Savings',
        type: 'Bank',
        balance: 0,
        openingBalance: 50000,
      );

  AccountModel ownCard() => AccountModel(
        id: 'own',
        name: 'HDFC Millennia',
        type: 'Credit',
        balance: 0,
        creditLimit: 100000,
        openingBalance: 60000,
        statementDay: 20,
        dueDay: 5,
      );

  AccountModel axis(String id, double available) => AccountModel(
        id: id,
        name: 'Axis $id',
        type: 'Credit',
        balance: 0,
        creditLimit: 300000,
        openingBalance: available,
        limitGroup: 'Axis',
      );

  AccountModel borrowed() => AccountModel(
        id: 'nithin',
        name: 'Amazon Pay ICICI',
        type: 'Credit',
        balance: 0,
        creditLimit: 32740,
        openingBalance: 0,
        heldBy: 'Nithin',
        statementDay: 12,
        dueDay: 30,
      );

  CategoryModel category(
    String id, {
    String type = 'Expense',
    bool through = false,
    bool charge = false,
    String? group,
    double? rate,
  }) =>
      CategoryModel(
        id: id,
        name: id,
        type: type,
        isPassThrough: through,
        isServiceCharge: charge,
        handlingGroup: group,
        expectedRate: rate,
      );

  TransactionModel tx(
    String id,
    String type,
    double amount,
    String account, {
    String? category,
    String? to,
    DateTime? on,
    String status = 'success',
    bool self = false,
    String title = 'Payment',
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
        status: status,
        isSelfTransfer: self,
      );

  final loan = LoanModel(
    id: 'car',
    name: 'Car loan',
    lender: 'Kotak',
    principal: 500000,
    annualInterestRate: 11,
    emiAmount: 10871,
    tenureMonths: 60,
    startDate: DateTime(2026, 1, 5),
  );

  final categories = [
    category('food'),
    category('shopping'),
    category('salary', type: 'Income'),
    category('rotation-in',
        type: 'Income', through: true, group: 'Card rotation'),
    category('rotation-out', through: true, group: 'Card rotation'),
    category('rotation-fee',
        charge: true, group: 'Card rotation', rate: 2.0),
  ];

  final transactions = [
    tx('groceries', 'Expense', 2000, 'hdfc',
        category: 'food', on: DateTime(2026, 12, 5)),
    tx('salary', 'Income', 80000, 'hdfc',
        category: 'salary', on: DateTime(2026, 12, 1)),
    // Captured from one side only: moves the balance, is not income.
    tx('selfmove', 'Income', 5000, 'hdfc',
        self: true, on: DateTime(2026, 12, 6)),
    // The card bill being paid. The purchases it settles are already on the
    // card, so counting this would report the same money leaving twice.
    tx('cardpay', 'Transfer', 10000, 'hdfc',
        to: 'own', on: DateTime(2026, 12, 10)),
    tx('swipe', 'Expense', 15000, 'own',
        category: 'shopping', on: DateTime(2026, 12, 8)),
    tx('handled-in', 'Income', 100000, 'hdfc',
        category: 'rotation-in', on: DateTime(2026, 12, 2)),
    tx('handled-out', 'Expense', 98000, 'hdfc',
        category: 'rotation-out', on: DateTime(2026, 12, 3)),
    tx('fee', 'Expense', 2000, 'hdfc',
        category: 'rotation-fee', on: DateTime(2026, 12, 4)),
    tx('unchecked', 'Expense', 500, 'hdfc',
        category: 'food', status: 'needs_review', on: DateTime(2026, 12, 20)),
    tx('november', 'Expense', 3000, 'hdfc',
        category: 'food', on: DateTime(2026, 11, 15)),
  ];

  FinancialSnapshot snapshot() => FinancialSnapshot(
        accounts: [bank(), ownCard(), axis('a1', 200000), axis('a2', 250000), borrowed()],
        transactions: transactions,
        categories: categories,
        loans: [loan],
        asOf: asOf,
      );

  Map<String, dynamic> body(AiAnswer answer) => answer.toJson();

  Map<String, dynamic> accountNamed(Map<String, dynamic> answer, String id) =>
      (answer['accounts'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((row) => row['id'] == id);

  group('every answer says what it is', () {
    test('it carries its name, the instant, the currency and the schema', () {
      final answer = body(getAccountBalances(snapshot()));
      expect(answer['query'], 'get_account_balances');
      expect(answer['as_of'], asOf.toIso8601String());
      expect(answer['currency'], 'INR');
      expect(answer['schema_version'], kAiSchemaVersion);
    });

    test('the queries named in the issue are the queries that exist', () {
      expect(kAiQueryNames, [
        'get_account_balances',
        'get_monthly_expenses',
        'get_upcoming_emis',
        'get_credit_card_dues',
        'search_transactions',
      ]);
    });
  });

  group('what each account holds', () {
    test('a bank balance is the opening balance plus the settled rows', () {
      // 50000 - 2000 + 80000 + 5000 - 10000 + 100000 - 98000 - 2000 - 3000
      final row = accountNamed(body(getAccountBalances(snapshot())), 'hdfc');
      expect(row['balance_available'], 120000);
    });

    test('a capture nobody has confirmed is left out of the balance', () {
      // The 500 needs_review row is in the ledger and not in the figure.
      final answer = body(getAccountBalances(snapshot()));
      expect(accountNamed(answer, 'hdfc')['balance_available'], 120000);
      expect((answer['totals'] as Map)['awaiting_review'], -500);
    });

    test('a card reports the credit it has left and what that means it owes',
        () {
      final row = accountNamed(body(getAccountBalances(snapshot())), 'own');
      // 60000 left, plus the 10000 bill payment, less the 15000 swipe.
      expect(row['balance_available'], 55000);
      expect(row['owed'], 45000);
      expect(row['utilisation'], 0.45);
    });

    test('card headroom is not added to the money the user has', () {
      final totals = body(getAccountBalances(snapshot()))['totals'] as Map;
      expect(totals['cash_and_bank'], 120000);
      expect(totals['owed_on_cards'], 45000 + 100000 + 50000 + 32740);
    });

    test('a borrowed card carries the debt but not the limit', () {
      final answer = body(getAccountBalances(snapshot()));
      final row = accountNamed(answer, 'nithin');
      expect(row['owed'], 32740);
      expect(row['is_own_card'], false);
      expect(row['held_by'], 'Nithin');
      // Own limits only: 100000 for the Millennia, 300000 for the Axis pool,
      // and nothing for Nithin's 32740.
      expect((answer['totals'] as Map)['own_credit_limit'], 400000);
    });

    test('a shared limit is counted once, not once per card', () {
      final answer = body(getAccountBalances(snapshot()));
      final a1 = accountNamed(answer, 'a1');
      expect(a1['credit_limit'], 300000);
      expect(a1['shares_limit_with'], ['Axis a2']);
      // Each card keeps its own debt; the headroom belongs to the pool.
      expect(a1['owed'], 100000);
      expect(a1['available_credit'], 150000);
      expect(a1['utilisation'], 0.5);
    });

    test('the figures agree with the functions the screens use', () {
      final snap = snapshot();
      final answer = body(getAccountBalances(snap));
      final totals = answer['totals'] as Map;
      expect(totals['cash_and_bank'],
          totalBalance(snap.accounts, snap.transactions));
      expect(totals['own_credit_limit'], totalCreditLimit(snap.accounts));
      expect(
        totals['net_worth'],
        closeTo(
          netWorthOf(
            accounts: snap.accounts,
            transactions: snap.transactions,
            loans: snap.loans,
            asOf: asOf,
          ),
          0.01,
        ),
      );
    });
  });

  group('one month', () {
    test('spending leaves out everything that was not spending', () {
      // Groceries 2000 + swipe 15000 + the handling fee 2000. Not the 98000
      // that only passed through, not the 10000 card payment, not the self
      // transfer, and not the 500 nobody has checked.
      final answer = body(getMonthlyExpenses(snapshot(), asOf));
      expect(answer['spent'], 19000);
      expect(answer['transaction_count'], 3);
      expect(answer['awaiting_review'], 500);
    });

    test('income leaves out money that only passed through', () {
      final answer = body(getMonthlyExpenses(snapshot(), asOf));
      expect(answer['earned'], 80000);
      expect(answer['net'], 61000);
    });

    test('it compares against the month before', () {
      final answer = body(getMonthlyExpenses(snapshot(), asOf));
      expect(answer['previous_month_spent'], 3000);
      // (19000 - 3000) / 3000
      expect(answer['change_on_last_month'], closeTo(5.33, 0.01));
    });

    test('a month still running is marked, and projected', () {
      final answer = body(getMonthlyExpenses(snapshot(), asOf));
      expect(answer['complete'], false);
      expect(answer['projected_month_total'], isNotNull);
    });

    test('a month already over is complete and not projected', () {
      final answer = body(getMonthlyExpenses(snapshot(), DateTime(2026, 11, 1)));
      expect(answer['complete'], true);
      expect(answer['projected_month_total'], isNull);
      expect(answer['spent'], 3000);
    });

    test('the handling arrangement is reported with what it cost', () {
      final answer = body(getMonthlyExpenses(snapshot(), asOf));
      final handling = (answer['money_handled'] as List).single as Map;
      expect(handling['name'], 'Card rotation');
      expect(handling['handled_in'], 100000);
      expect(handling['handled_out'], 98000);
      expect(handling['cost'], 2000);
      expect(handling['rate'], 2.0);
    });

    test('spending is broken down by category, largest first', () {
      final rows = (body(getMonthlyExpenses(snapshot(), asOf))['by_category']
              as List)
          .cast<Map>();
      expect(rows.first['name'], 'shopping');
      expect(rows.first['amount'], 15000);
      expect(rows.map((r) => r['name']), isNot(contains('rotation-out')));
    });
  });

  group('what is due next', () {
    test('a loan instalment is a commitment and is totalled', () {
      final answer = body(getUpcomingEmis(snapshot(), withinDays: 30));
      final loans = (answer['loan_instalments'] as List).cast<Map>();
      expect(loans, hasLength(1));
      expect(loans.single['lender'], 'Kotak');
      expect(answer['committed_total'], closeTo(10871, 0.01));
    });

    test('a card due date joins the list but keeps its own heading', () {
      final answer = body(getUpcomingEmis(snapshot(), withinDays: 30));
      final cards = (answer['card_payments_due'] as List).cast<Map>();
      // Nithin's card is due on the 30th, which is tomorrow.
      final first = cards.first;
      expect(first['id'], 'nithin');
      expect(first['days_away'], 1);
      expect(first['outstanding_derived'], 32740);
      // And it is never called a statement due.
      expect((answer['reading_notes'] as Map)['card_payments_due'],
          contains('not from a bank statement'));
    });

    test('nothing outside the window is reported', () {
      final answer = body(getUpcomingEmis(snapshot(), withinDays: 1));
      final cards = (answer['card_payments_due'] as List).cast<Map>();
      expect(cards.map((c) => c['id']), ['nithin']);
    });
  });

  group('cards', () {
    test('every card is listed, dearest first', () {
      final cards =
          (body(getCreditCardDues(snapshot()))['cards'] as List).cast<Map>();
      expect(cards.map((c) => c['id']), ['a1', 'a2', 'own', 'nithin']);
    });

    test('a shared limit appears once as a pool', () {
      final pools =
          (body(getCreditCardDues(snapshot()))['limit_pools'] as List).cast<Map>();
      expect(pools, hasLength(1));
      expect(pools.single['credit_limit'], 300000);
      expect(pools.single['owed'], 150000);
      expect(pools.single['available_credit'], 150000);
      expect(pools.single['cards'], ['Axis a1', 'Axis a2']);
    });

    test('what one person is owed is totalled across their cards', () {
      final totals = body(getCreditCardDues(snapshot()))['totals'] as Map;
      final people = (totals['owed_by_person'] as List).cast<Map>();
      final nithin = people.firstWhere((p) => p['who'] == 'Nithin');
      expect(nithin['owed'], 32740);
      expect(nithin['debts'], 1);
    });

    test('the pool figures agree with the shared-limit library', () {
      final snap = snapshot();
      final members = limitPoolMembers(snap.accounts[2], snap.accounts);
      final pool =
          (body(getCreditCardDues(snap))['limit_pools'] as List).single as Map;
      expect(pool['owed'], poolOwed(members, snap.transactions));
      expect(pool['available_credit'], poolAvailable(members, snap.transactions));
    });

    test('names of other people can be withheld without losing the debt', () {
      final answer =
          body(getCreditCardDues(snapshot(), names: AiNamePolicy.anonymous));
      final card = (answer['cards'] as List)
          .cast<Map>()
          .firstWhere((c) => c['id'] == 'nithin');
      expect(card['held_by'], startsWith('someone else'));
      expect(card['held_by'], isNot(contains('Nithin')));
      expect(card['owed'], 32740);
      final people =
          ((answer['totals'] as Map)['owed_by_person'] as List).cast<Map>();
      expect(people.every((p) => p['who'] != 'Nithin'), isTrue);
    });

    test('withheld names are still told apart from one another', () {
      // A list of debts all labelled the same reads as one person owed several
      // times, which is the opposite of what it says.
      final answer =
          body(getCreditCardDues(snapshot(), names: AiNamePolicy.anonymous));
      final people =
          ((answer['totals'] as Map)['owed_by_person'] as List).cast<Map>();
      final labels = people.map((p) => p['who'] as String).toList();
      expect(labels.toSet().length, labels.length,
          reason: 'two people were given the same stand-in name');
    });

    test('a stand-in means the same person in every answer', () {
      // A reader carrying "someone else 2" from the card list to the dues
      // total has to be right, or the numbering is worse than no numbering.
      final dues =
          body(getCreditCardDues(snapshot(), names: AiNamePolicy.anonymous));
      final balances =
          body(getAccountBalances(snapshot(), names: AiNamePolicy.anonymous));
      final inDues = (dues['cards'] as List)
          .cast<Map>()
          .firstWhere((c) => c['id'] == 'nithin')['held_by'];
      final inBalances = (balances['accounts'] as List)
          .cast<Map>()
          .firstWhere((a) => a['id'] == 'nithin')['held_by'];
      expect(inBalances, inDues);
    });

    test('a name is only withheld when the user asked for that', () {
      final answer =
          body(getCreditCardDues(snapshot(), names: AiNamePolicy.named));
      final card = (answer['cards'] as List)
          .cast<Map>()
          .firstWhere((c) => c['id'] == 'nithin');
      expect(card['held_by'], 'Nithin');
    });
  });

  group('searching, a page at a time', () {
    test('it says how many matched, not only how many it returned', () {
      final answer = body(searchTransactions(snapshot(), limit: 3));
      expect(answer['total_matching'], 10);
      expect(answer['returned'], 3);
      expect(answer['has_more'], true);
    });

    test('the last page says there is no more', () {
      final answer = body(searchTransactions(snapshot(), limit: 3, offset: 9));
      expect(answer['returned'], 1);
      expect(answer['has_more'], false);
    });

    test('an absurd limit is cut to the ceiling rather than honoured', () {
      final answer = body(searchTransactions(snapshot(), limit: 100000));
      expect(answer['limit'], kRowCeiling);
    });

    test('a limit of zero means the default, not an empty ledger', () {
      expect(resolveLimit(0), kDefaultRowLimit);
      expect(resolveLimit(-5), kDefaultRowLimit);
      expect(resolveLimit(null), kDefaultRowLimit);
      expect(resolveLimit(7), 7);
    });

    test('the window is inclusive at the start and exclusive at the end', () {
      final answer = body(searchTransactions(
        snapshot(),
        from: DateTime(2026, 12, 1),
        to: DateTime(2027, 1, 1),
      ));
      // Everything but the November row.
      expect(answer['total_matching'], 9);
    });

    test('a transfer is found from either end of it', () {
      final fromBank =
          body(searchTransactions(snapshot(), accountId: 'hdfc'));
      final toCard = body(searchTransactions(snapshot(), accountId: 'own'));
      List<Object?> ids(Map<String, dynamic> answer) =>
          (answer['transactions'] as List).cast<Map>().map((t) => t['id']).toList();
      expect(ids(fromBank), contains('cardpay'));
      expect(ids(toCard), contains('cardpay'));
    });

    test('each row says whether it counted as spending', () {
      final rows = (body(searchTransactions(snapshot()))['transactions'] as List)
          .cast<Map>();
      final byId = {for (final row in rows) row['id']: row};
      expect(byId['groceries']!['counts_as_spending'], true);
      expect(byId['cardpay']!['counts_as_spending'], false);
      expect(byId['handled-out']!['counts_as_spending'], false);
      expect(byId['handled-out']!['passes_through'], true);
      expect(byId['selfmove']!['counts_as_earning'], false);
      expect(byId['unchecked']!['counts_as_spending'], false);
      expect(byId['unchecked']!['status'], 'needs_review');
    });
  });

  group('read-only', () {
    test('asking every question changes nothing in the snapshot', () {
      final snap = snapshot();
      final before = [
        for (final tx in snap.transactions) '${tx.id}:${tx.amount}:${tx.status}'
      ];
      final balancesBefore = [
        for (final a in snap.accounts) '${a.id}:${a.openingBalance}:${a.creditLimit}'
      ];

      getAccountBalances(snap);
      getMonthlyExpenses(snap, asOf);
      getUpcomingEmis(snap);
      getCreditCardDues(snap);
      searchTransactions(snap, limit: kRowCeiling);

      expect([
        for (final tx in snap.transactions) '${tx.id}:${tx.amount}:${tx.status}'
      ], before);
      expect([
        for (final a in snap.accounts) '${a.id}:${a.openingBalance}:${a.creditLimit}'
      ], balancesBefore);
      expect(snap.transactions, hasLength(10));
      expect(snap.loans, hasLength(1));
    });
  });
}
