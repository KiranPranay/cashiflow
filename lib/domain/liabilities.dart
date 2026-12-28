/// Everything the user owes, in one list.
///
/// A credit card and a loan are the same thing from the user's side — somebody
/// else's money, with a cost attached — and splitting them across two screens
/// is how a person ends up knowing both figures and never the total. So they
/// are brought together here, and the differences between them are kept as
/// fields that may be null rather than as two separate shapes.
///
/// Nothing is stored. A card's debt is already derived from the ledger, a
/// loan's from its terms, and this derives the view from both.
library;

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/billing_cycle.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/shared_limits.dart';

enum LiabilityKind { creditCard, loan }

/// One debt, as it reads on screen.
class Liability {
  const Liability({
    required this.id,
    required this.name,
    required this.kind,
    required this.outstanding,
    this.subtitle = '',
    this.lender,
    this.monthlyPayment,
    this.annualRate,
    this.remainingMonths,
    this.remainingLabel,
    this.creditLimit,
    this.utilisation,
    this.sharedLimitNote,
    this.sharedAvailable,
    this.nextStatement,
    this.daysToNextStatement,
    this.nextDue,
    this.settles = true,
    this.paidShare,
  });

  final String id;
  final String name;
  final LiabilityKind kind;

  /// What is owed right now.
  final double outstanding;

  /// Who it is owed to, or what kind of card it is. A display line: it falls
  /// back to a generic word when nothing better is known, so do not build on
  /// it — use [lender].
  final String subtitle;

  /// Who the loan is actually with, when the user said. Null for a card, and
  /// null for a loan with no lender recorded, which is what makes it safe to
  /// name a debt by.
  final String? lender;

  /// What leaves the account each month. Null for a card: what the user pays
  /// is their own choice, and quoting the minimum due as a commitment would
  /// flatter the figure.
  final double? monthlyPayment;

  /// The yearly rate, when it is known. A card's rate is not recorded, and
  /// guessing at it would be worse than leaving it blank.
  final double? annualRate;

  final int? remainingMonths;
  final String? remainingLabel;

  final double? creditLimit;

  /// Share of the limit in use, 0..1. On a shared limit this is the pool's
  /// share, not the card's own: a card owing nothing is still against the
  /// ceiling when the card beside it has used the lot.
  final double? utilisation;

  /// Set when this card draws on a limit it shares, naming the others.
  final String? sharedLimitNote;

  /// Credit left across the shared pool. Null for a card with a limit of its
  /// own, where the card's own headroom is the whole story.
  final double? sharedAvailable;

  /// When this card's next bill is cut. Null for a loan, and for a card whose
  /// billing day has not been recorded.
  ///
  /// Not a payment due date — see [billing_cycle]. It is kept apart from
  /// [nextDue] for that reason: one is a date money must leave by, the other
  /// is the day the card decides what to ask for.
  final DateTime? nextStatement;

  /// Whole days until [nextStatement], 0 on the day itself.
  final int? daysToNextStatement;

  final DateTime? nextDue;

  /// False when a loan's instalment does not cover its interest.
  final bool settles;

  /// How much of the original borrowing has been paid off, 0..1. Null for a
  /// card, which has no beginning to measure from.
  final double? paidShare;

  /// How to name this debt in a sentence that stands on its own.
  ///
  /// Two loans of the same kind carry the same name — a personal loan from
  /// one bank and a personal loan from another are both "Personal loan" — so
  /// "Personal loan next, on 2 Jan" names neither of them. The lender is what
  /// tells them apart on a statement, so it is what goes in the sentence.
  /// On the card itself the lender is already on the line below, which is why
  /// this is only used where the name appears alone.
  String get sentenceName {
    final who = lender?.trim() ?? '';
    if (who.isEmpty || who.toLowerCase() == name.trim().toLowerCase()) {
      return name;
    }
    return '$name ($who)';
  }
}

/// Every card with a limit recorded, as a debt.
///
/// A card with no limit is left out rather than counted as zero: without a
/// limit the debt is genuinely unknown, and a total that quietly treats it as
/// nothing is worse than a total that says it is missing one.
List<Liability> cardLiabilities(
  Iterable<AccountModel> accounts,
  Iterable<TransactionModel> transactions, {
  DateTime? asOf,
}) {
  final out = <Liability>[];
  for (final account in accounts) {
    final owed = owedOn(account, transactions);
    if (owed == null) continue;
    // Cards sharing one sanctioned limit each keep their own debt — that is
    // what lands on each statement — but the limit, the headroom and the
    // share of it in use belong to the pool.
    final others = otherCardsOnTheLimit(account, accounts);
    final members = limitPoolMembers(account, accounts);
    final shared = others.isNotEmpty;
    out.add(Liability(
      id: account.id,
      name: account.name,
      kind: LiabilityKind.creditCard,
      // A card paid ahead of itself shows nothing owed rather than a negative
      // debt; the credit sitting on it is not money the user is liable for.
      outstanding: owed < 0 ? 0 : owed,
      // A card held by somebody else is still the user's debt, and it reads as
      // one — but it says whose card it is, because "pay this by the 20th"
      // means something different when the card is not yours.
      subtitle: account.isOwnCard
          ? 'Credit card'
          : "${account.heldBy!.trim()}'s card",
      lender: account.isOwnCard ? null : account.heldBy!.trim(),
      creditLimit: shared ? poolLimitOf(members) : account.creditLimit,
      utilisation: shared
          ? poolUtilisation(members, transactions)
          : creditUtilisationOf(account, transactions),
      sharedLimitNote: sharedLimitNote(others),
      sharedAvailable: shared ? poolAvailable(members, transactions) : null,
      // The billing day is a day of the month; which date that lands on next
      // only means anything relative to a given day, so without one the cycle
      // is left unsaid rather than guessed from the clock in here.
      nextStatement:
          asOf == null ? null : nextStatementOn(account.statementDay, asOf),
      daysToNextStatement:
          asOf == null ? null : daysToStatement(account.statementDay, asOf),
      // A card's due day makes it join "what is due next" on the same footing
      // as a loan instalment, which is the only way a borrowed card gets
      // noticed before the date rather than after it.
      nextDue: asOf == null ? null : nextDueOn(account.dueDay, asOf),
    ));
  }
  return out;
}

/// Every loan still running, as a debt.
List<Liability> loanLiabilities(Iterable<LoanModel> loans, DateTime asOf) {
  final out = <Liability>[];
  for (final loan in loans) {
    if (loan.closed) continue;
    final standing = loan.standing(asOf);
    if (standing.isSettled) continue;
    // Progress is measured against what was originally borrowed. A loan
    // entered part way through its life carries the balance it had on the day
    // it was typed in, and measuring against that would report a loan with
    // ten of twelve instalments behind it as nothing paid off at all.
    final borrowed = loan.principal > standing.outstanding
        ? loan.principal
        : loan.terms.openingBalance;
    out.add(Liability(
      id: loan.id,
      name: loan.name,
      kind: LiabilityKind.loan,
      outstanding: standing.outstanding,
      subtitle: loan.lender.trim().isEmpty ? 'Loan' : loan.lender.trim(),
      lender: loan.lender.trim().isEmpty ? null : loan.lender.trim(),
      monthlyPayment: standing.instalment,
      annualRate: loan.annualInterestRate,
      remainingMonths: standing.remainingInstalments,
      remainingLabel: standing.remainingTenureLabel,
      nextDue: standing.nextDue,
      settles: standing.settles,
      paidShare: borrowed <= 0
          ? null
          : ((borrowed - standing.outstanding) / borrowed).clamp(0.0, 1.0),
    ));
  }
  return out;
}

/// Everything owed, dearest first.
///
/// Ordered by what is owed rather than by kind, because the question the list
/// answers is "what do I owe", and the biggest answer belongs at the top
/// whether it is a card or a mortgage.
List<Liability> liabilitiesFrom({
  required Iterable<AccountModel> accounts,
  required Iterable<TransactionModel> transactions,
  required Iterable<LoanModel> loans,
  required DateTime asOf,
}) {
  final all = [
    ...cardLiabilities(accounts, transactions, asOf: asOf),
    ...loanLiabilities(loans, asOf),
  ]..sort((a, b) => b.outstanding.compareTo(a.outstanding));
  return all;
}

/// Everyone the user owes money to by name, and what each is owed.
///
/// Debts to one person arrive in different shapes — a loan on paper, a card of
/// theirs being rotated, three more cards beside it — and each shape is shown
/// on its own elsewhere. Somebody who borrows this way needs the other figure
/// too: not "what do I owe on the Amazon Pay card" but "what do I owe Nithin",
/// which is the number that decides whether the arrangement is still sane.
///
/// Keyed by the name as entered, with the dearest first. Debts with no name
/// against them — the user's own cards, a loan with no lender — are left out
/// rather than pooled under a blank, since the total of those is simply what
/// is owed overall.
List<({String who, double owed, int debts})> owedByPerson(
  Iterable<Liability> liabilities,
) {
  final totals = <String, ({double owed, int debts})>{};
  for (final l in liabilities) {
    final who = l.lender?.trim() ?? '';
    if (who.isEmpty) continue;
    final at = totals[who];
    totals[who] = (
      owed: (at?.owed ?? 0) + l.outstanding,
      debts: (at?.debts ?? 0) + 1,
    );
  }
  final out = [
    for (final e in totals.entries)
      (who: e.key, owed: e.value.owed, debts: e.value.debts)
  ];
  out.sort((a, b) => b.owed.compareTo(a.owed));
  return out;
}

/// What one person is owed across every shape of debt, or 0 when none.
double owedTo(String who, Iterable<Liability> liabilities) {
  final want = who.trim().toLowerCase();
  var total = 0.0;
  for (final l in liabilities) {
    if ((l.lender?.trim().toLowerCase() ?? '') == want) total += l.outstanding;
  }
  return total;
}

/// The total owed across everything in [liabilities].
double totalOutstanding(Iterable<Liability> liabilities) =>
    liabilities.fold<double>(0, (sum, l) => sum + l.outstanding);

/// What is committed every month before anything is decided: the instalments
/// that will leave the account whatever else happens.
///
/// Cards are not in this. What goes onto a card next month is a choice; an EMI
/// is not.
double monthlyCommitment(Iterable<Liability> liabilities) =>
    liabilities.fold<double>(0, (sum, l) => sum + (l.monthlyPayment ?? 0));

/// The next instalment due across every loan, or null when none is.
Liability? nextDueAmong(Iterable<Liability> liabilities) {
  Liability? soonest;
  for (final l in liabilities) {
    final due = l.nextDue;
    if (due == null) continue;
    if (soonest == null || due.isBefore(soonest.nextDue!)) soonest = l;
  }
  return soonest;
}

/// What the user owns less what they owe.
///
/// The figure that is actually theirs. Worth stating plainly: the app has
/// always been able to show a healthy balance while a car loan quietly ate the
/// whole of it.
double netWorthOf({
  required Iterable<AccountModel> accounts,
  required Iterable<TransactionModel> transactions,
  required Iterable<LoanModel> loans,
  required DateTime asOf,
}) {
  final owned = accounts
      .where((a) => !isCreditAccount(a))
      .fold<double>(0, (sum, a) => sum + currentBalanceOf(a, transactions));
  final owed = totalOutstanding(liabilitiesFrom(
    accounts: accounts,
    transactions: transactions,
    loans: loans,
    asOf: asOf,
  ));
  return owned - owed;
}
