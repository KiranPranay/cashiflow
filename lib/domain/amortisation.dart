/// What a loan actually costs, month by month.
///
/// A loan is the one thing in this app whose future is known in advance. Given
/// what was borrowed, the rate, and the instalment, every payment from now to
/// the last one is arithmetic — so the app works it out rather than asking the
/// user to keep a number up to date by hand, the way a stored balance always
/// drifts (see the opening-balance migration for how that went for accounts).
///
/// The schedule is walked month by month rather than solved in closed form.
/// It is at most a few hundred steps, and walking it gives the three things a
/// closed form does not: how much of each instalment is interest, what the
/// final part-payment comes to, and whether the loan settles at all.
library;

/// The rate a month, from the yearly rate a lender quotes.
///
/// Lenders in India quote a nominal annual rate and charge a twelfth of it
/// each month on the balance outstanding — not a true compounded twelfth root
/// — so this is a plain division on purpose.
double monthlyRateOf(double annualRatePercent) =>
    annualRatePercent / 100 / 12;

/// The instalment that clears [principal] over [months] at [annualRate].
///
/// The standard annuity formula. At zero interest it degenerates, so that case
/// is answered directly rather than dividing by nothing.
double emiFor({
  required double principal,
  required double annualRate,
  required int months,
}) {
  if (principal <= 0 || months <= 0) return 0;
  final r = monthlyRateOf(annualRate);
  if (r <= 0) return principal / months;
  final growth = _pow1p(r, months);
  return principal * r * growth / (growth - 1);
}

/// (1 + r) ^ n, written out because `pow` from dart:math returns num and this
/// is used in money arithmetic where an accidental int is a wrong answer.
double _pow1p(double r, int n) {
  var value = 1.0;
  for (var i = 0; i < n; i++) {
    value *= (1 + r);
  }
  return value;
}

/// One instalment in a loan's schedule.
class Instalment {
  const Instalment({
    required this.number,
    required this.due,
    required this.payment,
    required this.interest,
    required this.principal,
    required this.balanceAfter,
  });

  /// 1 for the first instalment.
  final int number;

  final DateTime due;

  /// What is paid this month. The last one is usually smaller: it is whatever
  /// is left, not a full instalment, and rounding a loan up at the end would
  /// quietly claim the user paid more than they did.
  final double payment;

  /// The part of [payment] that is the lender's, and is gone.
  final double interest;

  /// The part that reduces what is owed.
  final double principal;

  /// What is still owed once this instalment has been paid.
  final double balanceAfter;
}

/// The terms of a loan, as the lender set them.
class LoanTerms {
  const LoanTerms({
    required this.principal,
    required this.annualRate,
    required this.months,
    required this.start,
    this.emi,
    this.outstandingOverride,
    this.outstandingAsOf,
  });

  /// What was borrowed, or — with [outstandingOverride] — what was owed when
  /// the user started tracking it here.
  final double principal;

  /// The yearly rate, as a percentage: 9.25 means 9.25%.
  final double annualRate;

  /// How many instalments the loan runs for in total.
  final int months;

  /// When the first instalment is due.
  final DateTime start;

  /// The instalment the lender actually charges, when it is known.
  ///
  /// Worth storing rather than always deriving: lenders round, add fees, and
  /// occasionally charge a figure that does not match the formula. What the
  /// bank takes from the account each month is the truth, and a schedule built
  /// on a number the user never sees is a schedule they cannot check.
  final double? emi;

  /// What was owed on [outstandingAsOf], for a loan that was already running
  /// before this app knew about it.
  ///
  /// Without this the only options are to invent a start date that makes the
  /// arithmetic come out, or to make the user re-enter the balance every
  /// month. Both are worse than letting them copy one figure off a statement.
  final double? outstandingOverride;
  final DateTime? outstandingAsOf;

  /// The instalment to use: the lender's, when known, else the one the terms
  /// imply.
  double get instalment =>
      (emi != null && emi! > 0)
          ? emi!
          : emiFor(principal: principal, annualRate: annualRate, months: months);

  /// Where the schedule starts from: the stated balance when there is one,
  /// otherwise the sum borrowed.
  double get openingBalance => outstandingOverride ?? principal;

  /// When the first instalment in the schedule falls due.
  DateTime get firstDue {
    final from = outstandingAsOf;
    if (from == null) return start;
    // The stated balance is as of a date, so the next instalment after it is
    // where the schedule picks up.
    return addMonths(from, 1);
  }
}

/// [date] moved on by [months], keeping to the end of the month where the day
/// does not exist — 31 January plus one month is 28 February, not 3 March.
DateTime addMonths(DateTime date, int months) {
  final total = date.month - 1 + months;
  final year = date.year + (total ~/ 12);
  final month = (total % 12) + 1;
  final lastDay = DateTime(year, month + 1, 0).day;
  return DateTime(year, month, date.day > lastDay ? lastDay : date.day,
      date.hour, date.minute);
}

/// A loan that cannot clear: the instalment does not cover the interest, so
/// the balance grows every month.
///
/// Worth naming rather than looping forever. It happens with a mistyped rate,
/// and the honest answer on screen is "these terms do not add up", not a
/// schedule four hundred rows long.
const int kMaxInstalments = 600;

/// The whole schedule, from the first instalment still to come to the last.
///
/// Stops when the balance is cleared, when the term runs out, or when it
/// becomes clear the loan never settles.
List<Instalment> scheduleFor(LoanTerms terms) {
  final rate = monthlyRateOf(terms.annualRate);
  final payment = terms.instalment;
  var balance = terms.openingBalance;
  if (balance <= 0 || payment <= 0) return const [];

  final out = <Instalment>[];
  var due = terms.firstDue;

  // However many are left of the term, with a hard stop so a loan whose
  // instalment never covers its interest cannot spin.
  final limit = terms.months > 0 && terms.outstandingOverride == null
      ? terms.months
      : kMaxInstalments;

  for (var n = 1; n <= limit && balance > 0.005; n++) {
    final interest = balance * rate;
    // The instalment does not cover the interest: the debt grows every month
    // and the terms as entered never clear it. Say so rather than listing
    // hundreds of instalments that make it worse.
    if (payment <= interest) break;
    final principalPart = payment - interest;

    // The last instalment is whatever is left, not a full one — and at the end
    // of the term it also absorbs whatever rounding left behind. A lender
    // quoting ₹10,871 on a loan that needs ₹10,871.21 does not leave ₹17
    // outstanding for ever; they take it with the final payment.
    final isLast = n == limit;
    final absorbs = principalPart >= balance || (isLast && balance <= payment);
    final actual = absorbs ? balance + interest : payment;
    final paidOff = actual - interest;
    balance = balance - paidOff;
    if (balance < 0.005) balance = 0;
    out.add(Instalment(
      number: n,
      due: due,
      payment: actual,
      interest: interest,
      principal: paidOff,
      balanceAfter: balance,
    ));
    due = addMonths(due, 1);
  }
  return out;
}

/// Where a loan stands on a given day.
class LoanStanding {
  const LoanStanding({
    required this.outstanding,
    required this.paidInstalments,
    required this.remainingInstalments,
    required this.interestRemaining,
    required this.nextDue,
    required this.lastDue,
    required this.instalment,
    required this.settles,
  });

  /// What is still owed.
  final double outstanding;

  /// How many instalments have come and gone.
  final int paidInstalments;

  /// How many are left — the remaining tenure, in months.
  final int remainingInstalments;

  /// What the loan will still cost in interest if it runs to term.
  final double interestRemaining;

  /// When the next instalment falls due, or null once the loan is done.
  final DateTime? nextDue;

  /// When the last one does, or null if it never settles.
  final DateTime? lastDue;

  /// What comes out of the account each month.
  final double instalment;

  /// False when the instalment does not cover the interest, so the terms as
  /// entered never clear the debt.
  final bool settles;

  bool get isSettled => outstanding <= 0.005;

  /// Remaining tenure as "2 yr 4 mo", or "4 months".
  String get remainingTenureLabel {
    if (isSettled) return 'Settled';
    if (!settles) return 'These terms never clear';
    final years = remainingInstalments ~/ 12;
    final months = remainingInstalments % 12;
    if (years == 0) return '$months month${months == 1 ? '' : 's'} left';
    if (months == 0) return '$years year${years == 1 ? '' : 's'} left';
    return '$years yr $months mo left';
  }
}

/// Where the loan stands as of [asOf], which is normally today.
LoanStanding standingAt(LoanTerms terms, DateTime asOf) {
  final schedule = scheduleFor(terms);
  final instalment = terms.instalment;

  if (schedule.isEmpty) {
    return LoanStanding(
      outstanding: terms.openingBalance <= 0 ? 0 : terms.openingBalance,
      paidInstalments: 0,
      remainingInstalments: 0,
      interestRemaining: 0,
      nextDue: null,
      lastDue: null,
      instalment: instalment,
      settles: terms.openingBalance <= 0,
    );
  }

  // An instalment counts as paid once its due date has passed. The ledger is
  // not consulted on purpose: a missed payment shows up as the bank's own
  // reminder, and guessing at it here would quietly restate the debt.
  final paid = schedule.where((i) => !i.due.isAfter(asOf)).toList();
  final left = schedule.where((i) => i.due.isAfter(asOf)).toList();

  final outstanding = paid.isEmpty ? terms.openingBalance : paid.last.balanceAfter;
  final settles = schedule.last.balanceAfter <= 0.005;

  return LoanStanding(
    outstanding: outstanding,
    paidInstalments: paid.length,
    remainingInstalments: left.length,
    interestRemaining: left.fold<double>(0, (sum, i) => sum + i.interest),
    nextDue: left.isEmpty ? null : left.first.due,
    lastDue: settles ? schedule.last.due : null,
    instalment: instalment,
    settles: settles,
  );
}

/// What the loan costs in interest over its whole life, from where it stands.
double totalInterestOf(LoanTerms terms) =>
    scheduleFor(terms).fold<double>(0, (sum, i) => sum + i.interest);
