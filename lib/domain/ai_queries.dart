/// Bounded, read-only questions the ledger can answer.
///
/// This is the seam an assistant talks to, and it is deliberately narrow. The
/// alternative — handing something the Hive boxes, or a copy of the backup —
/// means every question is answered by reading everything, and the answer to
/// "what did I spend in December" arrives with the Gemini key attached. So the
/// questions are enumerated here instead, each one returning a fixed shape.
///
/// Three properties are the whole design:
///
///  - **Read-only.** Nothing here takes a repository, a box or a `ref`. A
///    query is a function of a [FinancialSnapshot] and its arguments, so there
///    is no write path to audit: there is nothing to write with.
///  - **Bounded.** Every query that can return rows takes a limit with a hard
///    ceiling, and says how many it left behind. An assistant that asks for
///    everything gets a page and a count, not the ledger.
///  - **Already reconciled.** Nothing recomputes what the screens compute.
///    Spending comes from [countsAsSpending], card debt from [owedOn], loan
///    standing from the loan's own schedule. If an answer here disagreed with
///    the app, the answer would be the wrong one — and a figure quoted by an
///    assistant is exactly the figure a person will not check.
///
/// That last point is why the accounting rules are not re-stated here. Self
/// transfers, card rotations, pass-through money and reconciliation entries
/// are all excluded from spending, because the functions this calls exclude
/// them; about ₹1.7 lakh of phantom spending in a four-month window hangs on
/// getting that right, and it is not worth getting right twice.
///
/// What this cannot answer is said plainly rather than guessed at. Card
/// statements live in Card Ledger, in their own file, keyed to what the bank
/// asked for; the figures here are derived from the payments this app watched
/// go past. Those are two different numbers and they are allowed to differ, so
/// every card answer says which one it is.
library;

import 'package:cashi_flow/domain/ai_redaction.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/billing_cycle.dart';
import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/pass_through.dart';
import 'package:cashi_flow/domain/shared_limits.dart';
import 'package:cashi_flow/domain/spending.dart';

/// The currency every figure in this app is in.
///
/// Stated in the output rather than assumed. A bare "32740" in a chat window
/// is a number an assistant will happily call dollars.
const String kCurrency = 'INR';

/// The shape of the answers. Bumped when a field changes meaning or leaves.
///
/// Read by whatever consumes an export: a file produced last month and read
/// today must either be understood or be refused, never misread.
const int kAiSchemaVersion = 1;

/// The most rows any single query will return, whatever it is asked for.
///
/// A ceiling rather than a default. The ledger this was built against holds
/// several thousand transactions; handing all of them to an assistant costs
/// the user tokens to be told what a two-line summary would have said.
const int kRowCeiling = 500;

/// The default page size when a caller does not say.
const int kDefaultRowLimit = 100;

/// Said on every card answer, so the figure cannot be mistaken for the bill.
const String kDerivedCardNote =
    'Derived from the payments this app recorded, not from a bank statement. '
    'Statement dues are held separately in Card Ledger and may differ.';

/// Everything a query may read: one consistent view of the ledger.
///
/// Taken as a snapshot rather than fetched per query so that two figures in
/// one answer cannot come from two different instants — a balance from before
/// a payment landed beside a total from after it is a bug that only shows up
/// under someone else's eyes.
class FinancialSnapshot {
  const FinancialSnapshot({
    required this.accounts,
    required this.transactions,
    required this.categories,
    required this.loans,
    required this.asOf,
  });

  final List<AccountModel> accounts;
  final List<TransactionModel> transactions;
  final List<CategoryModel> categories;
  final List<LoanModel> loans;

  /// The instant every figure is as at. Passed in, never read from the clock,
  /// so the same snapshot always gives the same answers.
  final DateTime asOf;

  /// Which categories hold money that only passes through, and which hold the
  /// fees for moving it. Read once; every query needs it.
  PassThroughRules get rules => PassThroughRules.from(categories);

  Map<String, AccountModel> get accountsById =>
      {for (final a in accounts) a.id: a};

  Map<String, CategoryModel> get categoriesById =>
      {for (final c in categories) c.id: c};

  /// Stand-in names for everyone this ledger owes or borrows from.
  ///
  /// Built from the whole snapshot, card holders and lenders together, so a
  /// number means the same person in every answer taken from it. Empty when
  /// names are being given, because then there is nothing to stand in for.
  Map<String, String> standInsUnder(AiNamePolicy names) =>
      names.includeHolderNames
          ? const {}
          : standInsFor([
              for (final account in accounts) account.heldBy,
              for (final loan in loans) loan.lender,
            ]);
}

/// How names of other people are handled in an answer.
class AiNamePolicy {
  const AiNamePolicy({this.includeHolderNames = true});

  /// Whether to name the person whose card is being rotated.
  ///
  /// The debt is reported either way. Only the name is in question, and it is
  /// somebody else's.
  final bool includeHolderNames;

  static const AiNamePolicy named = AiNamePolicy();
  static const AiNamePolicy anonymous = AiNamePolicy(includeHolderNames: false);
}

/// Clamps a caller's row count into something sane.
///
/// Zero and negatives mean "the default" rather than "none": a query that
/// silently returned nothing because a limit arrived as 0 would read as an
/// empty ledger.
int resolveLimit(int? asked) {
  if (asked == null || asked <= 0) return kDefaultRowLimit;
  return asked > kRowCeiling ? kRowCeiling : asked;
}

/// An answer: its name, what it was asked, and the figures.
///
/// Carries the query name and the instant so a result pasted somewhere on its
/// own still says what it is and when it was true.
class AiAnswer {
  const AiAnswer(this.query, this.asOf, this.body);

  final String query;
  final DateTime asOf;
  final Map<String, dynamic> body;

  Map<String, dynamic> toJson() => {
        'query': query,
        'as_of': asOf.toIso8601String(),
        'currency': kCurrency,
        'schema_version': kAiSchemaVersion,
        ...body,
      };
}

double _round(double value) => (value * 100).roundToDouble() / 100;

/// Rounds, or keeps a genuine null. Null means "not known", which is a
/// different answer to zero and must survive as one.
double? _roundOrNull(double? value) => value == null ? null : _round(value);

String? _iso(DateTime? value) => value?.toIso8601String();

/// Whole days from [asOf] to [then], 0 on the day itself.
int? _daysAway(DateTime? then, DateTime asOf) {
  if (then == null) return null;
  final from = DateTime(asOf.year, asOf.month, asOf.day);
  return DateTime(then.year, then.month, then.day).difference(from).inDays;
}

/// What each account holds, and what each card owes.
///
/// Cards are reported with the rest rather than on a screen of their own, but
/// their figure is not added to the money the user has: a card's balance is
/// headroom on the bank's money, and totalling the two inflates what somebody
/// owns by the size of their unused limit.
AiAnswer getAccountBalances(
  FinancialSnapshot snapshot, {
  AiNamePolicy names = AiNamePolicy.named,
}) {
  final rows = <Map<String, dynamic>>[];
  for (final account in snapshot.accounts) {
    rows.add(_accountRow(account, snapshot, names));
  }
  rows.sort((a, b) => (a['name'] as String).compareTo(b['name'] as String));

  return AiAnswer('get_account_balances', snapshot.asOf, {
    'accounts': rows,
    'totals': {
      'cash_and_bank':
          _round(totalBalance(snapshot.accounts, snapshot.transactions)),
      'owed_on_cards': _round(totalOwed(snapshot.accounts, snapshot.transactions)),
      // Only the user's own limits. A borrowed card's headroom belongs to the
      // person who lent it and could be withdrawn tomorrow.
      'own_credit_limit': _round(totalCreditLimit(snapshot.accounts)),
      'net_worth': _round(netWorthOf(
        accounts: snapshot.accounts,
        transactions: snapshot.transactions,
        loans: snapshot.loans,
        asOf: snapshot.asOf,
      )),
      'awaiting_review': _round(awaitingReviewTotal(
        snapshot.transactions,
        accounts: snapshot.accounts,
      )),
    },
    'reading_notes': {
      'card_balances':
          'A card balance is credit still available, not money held. It is '
              'not part of cash_and_bank.',
      'awaiting_review':
          'Captured payments nobody has confirmed yet. Not counted in any '
              'balance above.',
    },
  });
}

Map<String, dynamic> _accountRow(
  AccountModel account,
  FinancialSnapshot snapshot,
  AiNamePolicy names,
) {
  final row = <String, dynamic>{
    'id': account.id,
    'name': maskFreeText(account.name),
    'type': account.type,
    'balance_available': _round(currentBalanceOf(account, snapshot.transactions)),
  };
  if (!isCreditAccount(account)) return row;

  final standIns = snapshot.standInsUnder(names);
  final others = otherCardsOnTheLimit(account, snapshot.accounts);
  row.addAll({
    'credit_limit': _round(account.creditLimit),
    'owed': _roundOrNull(owedOn(account, snapshot.transactions)),
    'available_credit': _roundOrNull(
      availableCreditFor(account, snapshot.accounts, snapshot.transactions),
    ),
    'utilisation': _roundOrNull(
      others.isEmpty
          ? creditUtilisationOf(account, snapshot.transactions)
          : poolUtilisation(
              limitPoolMembers(account, snapshot.accounts),
              snapshot.transactions,
            ),
    ),
    'is_own_card': account.isOwnCard,
    'held_by': holderLabel(account.heldBy,
        includeNames: names.includeHolderNames, standIns: standIns),
    'statement_day': account.statementDay,
    'due_day': account.dueDay,
  });
  if (account.limitGroup != null && others.isNotEmpty) {
    row['limit_group'] = maskFreeText(account.limitGroup!);
    row['shares_limit_with'] = [
      for (final a in others) maskFreeText(a.name),
    ];
  }
  return row;
}

/// One month's spending, earning and where it went.
///
/// [month] is any instant inside the month wanted. A month already over is
/// reported as at its last day; the month in progress is reported as at
/// [FinancialSnapshot.asOf], so the projection does not pretend the month is
/// finished.
AiAnswer getMonthlyExpenses(FinancialSnapshot snapshot, DateTime month) {
  final from = startOfMonth(month);
  final to = monthBefore(from, -1);
  final rules = snapshot.rules;
  final asOfInMonth =
      (snapshot.asOf.year == from.year && snapshot.asOf.month == from.month)
          ? snapshot.asOf
          : endOfMonth(from);

  final overview = overviewFor(snapshot.transactions,
      now: asOfInMonth, rules: rules);
  final byCategory =
      spendByCategory(snapshot.transactions, snapshot.categories,
          from: from, to: to);
  final merchants = topMerchants(snapshot.transactions,
      from: from, to: to, limit: 10, rules: rules);
  final handling = handlingBetween(snapshot.transactions, snapshot.categories,
      from: from, to: to);

  return AiAnswer('get_monthly_expenses', snapshot.asOf, {
    'month':
        '${from.year}-${from.month.toString().padLeft(2, '0')}',
    'period': {'from': _iso(from), 'to_exclusive': _iso(to)},
    'complete': !overview.isPartial,
    'spent': _round(overview.spent),
    'earned': _round(overview.earned),
    'net': _round(overview.net),
    'previous_month_spent': _round(overview.previousSpent),
    'change_on_last_month': _roundOrNull(overview.changeOnLastMonth),
    'transaction_count': overview.transactionCount,
    'daily_average': _round(overview.dailyAverage),
    'projected_month_total': overview.isPartial ? _round(overview.projected) : null,
    'awaiting_review': _round(overview.awaitingReview),
    'by_category': [
      for (final row in byCategory)
        {
          'category_id': row.categoryId,
          'name': maskFreeText(row.name),
          'amount': _round(row.amount),
          'count': row.count,
          'share': _round(row.share),
        }
    ],
    'top_merchants': [
      for (final row in merchants)
        {
          'name': maskFreeText(row.name),
          'amount': _round(row.amount),
          'count': row.count,
        }
    ],
    'money_handled': [
      for (final group in handling)
        {
          'name': maskFreeText(group.name),
          'handled_in': _round(group.handledIn),
          'handled_out': _round(group.handledOut),
          'cost': _round(group.cost),
          'rate': _roundOrNull(group.rate),
          'expected_rate': _roundOrNull(group.expectedRate),
          'fee_was_deducted': group.feeWasDeducted,
          'still_to_come_back': _round(group.stillToComeBack),
        }
    ],
    'excluded_from_spending':
        'Self transfers, credit card payments, money that only passed through, '
            'reconciliation entries, and captures nobody has confirmed yet.',
  });
}

/// What is committed to leave in the next [withinDays] days.
///
/// Loans and cards are kept in separate lists because they are different
/// promises. A loan instalment leaves whatever else happens. What a card asks
/// for is the bill, which this app derives rather than reads — so a card
/// appears here with its due date and its derived outstanding, and says so.
AiAnswer getUpcomingEmis(
  FinancialSnapshot snapshot, {
  int withinDays = 30,
  AiNamePolicy names = AiNamePolicy.named,
}) {
  final days = withinDays <= 0 ? 30 : withinDays;
  final standIns = snapshot.standInsUnder(names);
  final horizon = DateTime(snapshot.asOf.year, snapshot.asOf.month,
      snapshot.asOf.day + days, 23, 59, 59);

  final loans = <Map<String, dynamic>>[];
  var committed = 0.0;
  for (final liability
      in loanLiabilities(snapshot.loans, snapshot.asOf)) {
    final due = liability.nextDue;
    if (due == null || due.isAfter(horizon)) continue;
    committed += liability.monthlyPayment ?? 0;
    loans.add({
      'id': liability.id,
      'name': maskFreeText(liability.name),
      'lender': maskOptional(liability.lender),
      'amount': _roundOrNull(liability.monthlyPayment),
      'due_on': _iso(due),
      'days_away': _daysAway(due, snapshot.asOf),
      'outstanding': _round(liability.outstanding),
      'instalments_left': liability.remainingMonths,
      'settles': liability.settles,
    });
  }
  loans.sort((a, b) => (a['due_on'] as String).compareTo(b['due_on'] as String));

  final cards = <Map<String, dynamic>>[];
  for (final account in snapshot.accounts) {
    if (!isCreditAccount(account)) continue;
    final due = nextDueOn(account.dueDay, snapshot.asOf);
    if (due == null || due.isAfter(horizon)) continue;
    cards.add({
      'id': account.id,
      'name': maskFreeText(account.name),
      'held_by': holderLabel(account.heldBy,
          includeNames: names.includeHolderNames, standIns: standIns),
      'due_on': _iso(due),
      'days_away': _daysAway(due, snapshot.asOf),
      'outstanding_derived': _roundOrNull(owedOn(account, snapshot.transactions)),
    });
  }
  cards.sort((a, b) => (a['due_on'] as String).compareTo(b['due_on'] as String));

  return AiAnswer('get_upcoming_emis', snapshot.asOf, {
    'within_days': days,
    'window': {'from': _iso(snapshot.asOf), 'to': _iso(horizon)},
    'loan_instalments': loans,
    'committed_total': _round(committed),
    'card_payments_due': cards,
    'reading_notes': {
      'loan_instalments': 'These leave the account whatever else happens.',
      'card_payments_due': kDerivedCardNote,
    },
  });
}

/// What every card owes, with the limits each one actually draws on.
///
/// Pools are reported separately from cards. Two cards on one sanctioned limit
/// each carry their own outstanding — that is what lands on each statement —
/// but there is one limit and one lot of headroom between them, and reporting
/// the limit twice is how a total comes out at double.
AiAnswer getCreditCardDues(
  FinancialSnapshot snapshot, {
  AiNamePolicy names = AiNamePolicy.named,
}) {
  final standIns = snapshot.standInsUnder(names);
  final cards = <Map<String, dynamic>>[];
  for (final account in snapshot.accounts) {
    if (!isCreditAccount(account)) continue;
    final owed = owedOn(account, snapshot.transactions);
    final others = otherCardsOnTheLimit(account, snapshot.accounts);
    cards.add({
      'id': account.id,
      'name': maskFreeText(account.name),
      'is_own_card': account.isOwnCard,
      'held_by': holderLabel(account.heldBy,
          includeNames: names.includeHolderNames, standIns: standIns),
      'credit_limit': account.creditLimit <= 0 ? null : _round(account.creditLimit),
      'owed': _roundOrNull(owed),
      'available_credit': _roundOrNull(
        availableCreditFor(account, snapshot.accounts, snapshot.transactions),
      ),
      'utilisation': _roundOrNull(
        others.isEmpty
            ? creditUtilisationOf(account, snapshot.transactions)
            : poolUtilisation(
                limitPoolMembers(account, snapshot.accounts),
                snapshot.transactions,
              ),
      ),
      'shares_limit_with': [for (final a in others) maskFreeText(a.name)],
      'statement_day': account.statementDay,
      'due_day': account.dueDay,
      'next_statement': _iso(nextStatementOn(account.statementDay, snapshot.asOf)),
      'next_due': _iso(nextDueOn(account.dueDay, snapshot.asOf)),
      'days_to_next_due':
          _daysAway(nextDueOn(account.dueDay, snapshot.asOf), snapshot.asOf),
    });
  }
  cards.sort((a, b) =>
      ((b['owed'] as double?) ?? 0).compareTo((a['owed'] as double?) ?? 0));

  // One entry per sanctioned limit that more than one card draws on.
  final pools = <Map<String, dynamic>>[];
  final seen = <String>{};
  for (final account in snapshot.accounts) {
    final key = limitPoolOf(account);
    if (key == null) continue;
    final members = limitPoolMembers(account, snapshot.accounts);
    if (members.length < 2) continue;
    final who = (account.heldBy ?? '').trim();
    if (!seen.add('$key|$who')) continue;
    pools.add({
      'limit_group': maskFreeText(key),
      'held_by': holderLabel(account.heldBy,
          includeNames: names.includeHolderNames, standIns: standIns),
      'cards': [for (final m in members) maskFreeText(m.name)],
      'credit_limit': _round(poolLimitOf(members)),
      'owed': _round(poolOwed(members, snapshot.transactions)),
      'available_credit': _roundOrNull(poolAvailable(members, snapshot.transactions)),
      'utilisation': _roundOrNull(poolUtilisation(members, snapshot.transactions)),
    });
  }

  final liabilities = liabilitiesFrom(
    accounts: snapshot.accounts,
    transactions: snapshot.transactions,
    loans: snapshot.loans,
    asOf: snapshot.asOf,
  );

  return AiAnswer('get_credit_card_dues', snapshot.asOf, {
    'cards': cards,
    'limit_pools': pools,
    'totals': {
      'owed_on_cards': _round(totalOwed(snapshot.accounts, snapshot.transactions)),
      'own_credit_limit': _round(totalCreditLimit(snapshot.accounts)),
      'owed_by_person': [
        for (final row in owedByPerson(liabilities))
          {
            'who': names.includeHolderNames
                ? maskFreeText(row.who)
                : (standIns[row.who.trim()] ?? kSomeoneElse),
            'owed': _round(row.owed),
            'debts': row.debts,
          }
      ],
    },
    'reading_note': kDerivedCardNote,
  });
}

/// Transactions matching a narrow filter, a page at a time.
///
/// [from] is inclusive and [to] exclusive, matching the month arithmetic used
/// everywhere else, so nothing can land in two windows at once.
///
/// Every row says whether it counted as spending. A ledger full of self
/// transfers and card payments is honest about what it holds; an assistant
/// that adds up the `amount` column without that flag will be wrong, and the
/// flag is the cheapest way to stop it.
AiAnswer searchTransactions(
  FinancialSnapshot snapshot, {
  DateTime? from,
  DateTime? to,
  String? categoryId,
  String? accountId,
  String? type,
  int? limit,
  int offset = 0,
}) {
  final rules = snapshot.rules;
  final accounts = snapshot.accountsById;
  final categories = snapshot.categoriesById;
  final take = resolveLimit(limit);
  final skip = offset < 0 ? 0 : offset;

  final matched = <TransactionModel>[];
  for (final tx in snapshot.transactions) {
    if (!isVisible(tx)) continue;
    if (from != null && tx.timestamp.isBefore(from)) continue;
    if (to != null && !tx.timestamp.isBefore(to)) continue;
    if (categoryId != null && tx.categoryId != categoryId) continue;
    if (accountId != null && !touchesAccount(tx, accountId)) continue;
    if (type != null && tx.type != type) continue;
    matched.add(tx);
  }
  matched.sort((a, b) => b.timestamp.compareTo(a.timestamp));

  final page = matched.skip(skip).take(take).toList();

  return AiAnswer('search_transactions', snapshot.asOf, {
    'filters': {
      'from': _iso(from),
      'to_exclusive': _iso(to),
      'category_id': categoryId,
      'account_id': accountId,
      'type': type,
    },
    'total_matching': matched.length,
    'offset': skip,
    'returned': page.length,
    'limit': take,
    'has_more': skip + page.length < matched.length,
    'transactions': [
      for (final tx in page)
        transactionRow(tx,
            accounts: accounts, categories: categories, rules: rules)
    ],
  });
}

/// One transaction, with only the fields an export may carry.
///
/// Public because the export builds its detail rows from the same function:
/// two code paths describing a transaction differently is how one of them ends
/// up carrying the reference number.
Map<String, dynamic> transactionRow(
  TransactionModel tx, {
  required Map<String, AccountModel> accounts,
  required Map<String, CategoryModel> categories,
  required PassThroughRules rules,
}) {
  final category = categories[tx.categoryId];
  return {
    'id': tx.id,
    'date': tx.timestamp.toIso8601String(),
    'amount': _round(tx.amount),
    'title': maskFreeText(tx.title),
    'type': tx.type,
    'account_id': tx.accountId,
    'account': maskOptional(accounts[tx.accountId]?.name),
    // Carried so a transfer row says both ends. Without it a reader filtering
    // by account sees money leave and never arrive, and touchesAccount — which
    // every balance in the app goes through — cannot be reproduced from a row.
    'to_account_id': tx.destinationAccountId,
    'to_account': maskOptional(accounts[tx.destinationAccountId]?.name),
    'category_id': tx.categoryId,
    'category': category == null ? null : maskFreeText(category.name),
    'note': maskOptional(tx.description),
    'status': tx.status,
    'is_self_transfer': tx.isSelfTransfer,
    'passes_through': rules.movesThrough(tx.categoryId),
    'counts_as_spending': countsAsSpending(tx, rules: rules),
    'counts_as_earning': countsAsEarning(tx, rules: rules),
  };
}

/// Every loan still running, as the export and the EMI query both report it.
List<Map<String, dynamic>> loanRows(FinancialSnapshot snapshot) {
  final rows = <Map<String, dynamic>>[];
  for (final loan in snapshot.loans) {
    if (loan.closed) continue;
    final standing = loan.standing(snapshot.asOf);
    if (standing.isSettled) continue;
    rows.add({
      'id': loan.id,
      'name': maskFreeText(loan.name),
      'lender': maskOptional(loan.lender),
      'outstanding': _round(standing.outstanding),
      'instalment': _round(standing.instalment),
      'annual_rate': _round(loan.annualInterestRate),
      'instalments_paid': standing.paidInstalments,
      'instalments_left': standing.remainingInstalments,
      'interest_remaining': _round(standing.interestRemaining),
      'next_due': _iso(standing.nextDue),
      'last_due': _iso(standing.lastDue),
      'settles': standing.settles,
    });
  }
  rows.sort((a, b) =>
      (b['outstanding'] as double).compareTo(a['outstanding'] as double));
  return rows;
}

/// The queries this layer answers, by the names the issue gave them.
///
/// A list rather than a switch: it is what tells a caller — and the export's
/// own header — what may be asked, without anybody reading the source.
const List<String> kAiQueryNames = [
  'get_account_balances',
  'get_monthly_expenses',
  'get_upcoming_emis',
  'get_credit_card_dues',
  'search_transactions',
];
