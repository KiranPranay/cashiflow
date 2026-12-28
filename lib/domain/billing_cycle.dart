/// When a card's bill is generated.
///
/// A credit card has two dates that matter and they are not the same: the day
/// the statement is cut, and the day the payment is due. This is the first of
/// them. It is the more useful one to know in advance, because it decides
/// which statement a purchase lands on — buy the day before the bill is cut
/// and the money is due in a fortnight, buy the day after and the same
/// purchase gets nearly two months.
///
/// Only the day of the month is stored. Banks cut on a fixed day, so a day
/// number stays true while a stored date would need rewriting every month.
library;

/// A statement day that can exist, or null.
///
/// Anything outside 1–31 is not a day of the month, and a card that has never
/// had one recorded reads as null here rather than as the 1st.
int? validStatementDay(int? day) =>
    (day == null || day < 1 || day > 31) ? null : day;

/// The next time the bill is cut, on or after [asOf].
///
/// The day the bill is generated counts as still to come: a statement cut
/// today is today's news, not last month's. Null when no day is recorded.
DateTime? nextStatementOn(int? day, DateTime asOf) {
  final wanted = validStatementDay(day);
  if (wanted == null) return null;

  final today = DateTime(asOf.year, asOf.month, asOf.day);
  final thisMonth = _dayIn(today.year, today.month, wanted);
  if (!thisMonth.isBefore(today)) return thisMonth;

  final nextMonth = today.month == 12
      ? DateTime(today.year + 1, 1)
      : DateTime(today.year, today.month + 1);
  return _dayIn(nextMonth.year, nextMonth.month, wanted);
}

/// A payment-due day that can exist, or null.
int? validDueDay(int? day) => (day == null || day < 1 || day > 31) ? null : day;

/// The next date the card's payment is due, on or after [asOf].
///
/// The other half of the cycle this library opens by describing. Money due
/// today still has to leave today, so the day itself counts as still to come,
/// exactly as a statement cut today does. Null when no day is recorded.
DateTime? nextDueOn(int? day, DateTime asOf) =>
    nextStatementOn(validDueDay(day), asOf);

/// How many whole days until the bill is cut: 0 when it is cut today.
///
/// Null when no day is recorded, which is not the same as zero — "no bill date
/// on file" and "the bill is cut today" are opposite kinds of answer.
int? daysToStatement(int? day, DateTime asOf) {
  final next = nextStatementOn(day, asOf);
  if (next == null) return null;
  return next.difference(DateTime(asOf.year, asOf.month, asOf.day)).inDays;
}

/// [wanted] in that month, pulled back when the month is too short for it.
///
/// A card that cuts on the 31st still cuts in February; the bank does it on
/// the last day. Moving forward into March instead would put the date in the
/// wrong statement period.
DateTime _dayIn(int year, int month, int wanted) {
  final lastDay = DateTime(year, month + 1, 0).day;
  return DateTime(year, month, wanted > lastDay ? lastDay : wanted);
}
