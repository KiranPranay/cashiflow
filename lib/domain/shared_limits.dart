/// Cards that are issued against one sanctioned limit.
///
/// Not every card comes with a limit of its own. A Flipkart Axis card opened
/// beside an Axis Privilege card draws on the same pool: spending on either
/// one leaves less for both, and the bank sanctions the pair once. Two cards,
/// one limit.
///
/// Treating such a pair as two independent limits goes wrong twice over. The
/// headroom doubles, which flatters the figure. Worse, so does the debt —
/// what a card owes is derived as the gap between its limit and the credit it
/// has left, so a second card carrying the same limit and the same remaining
/// credit reports the same debt a second time.
///
/// The rule here is narrow: only the LIMIT is shared. Each card keeps its own
/// ledger and so its own outstanding, which is what lands on each statement
/// and what the user actually pays. What belongs to the pool is the limit, and
/// therefore the headroom and the share-of-limit figure.
library;

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';

/// The pool [account] belongs to, or null when its limit is its own.
///
/// Blank labels are treated as no label: a card whose group is an empty string
/// shares with nobody, and must not be pooled with every other blank one.
String? limitPoolOf(AccountModel account) {
  if (!isCreditAccount(account)) return null;
  final key = account.limitGroup?.trim();
  if (key == null || key.isEmpty) return null;
  return key;
}

/// Every card drawing on the same limit as [account], [account] included.
///
/// A card with no pool is a pool of one, so callers never need a special case.
List<AccountModel> limitPoolMembers(
  AccountModel account,
  Iterable<AccountModel> accounts,
) {
  final key = limitPoolOf(account);
  if (key == null) return [account];
  // Two people can both label a pool "Axis" without sharing a rupee of it, so
  // the holder is part of what makes a pool, not just the label.
  final who = (account.heldBy ?? '').trim();
  final members = [
    for (final a in accounts)
      if (limitPoolOf(a) == key && (a.heldBy ?? '').trim() == who) a
  ];
  if (members.every((a) => a.id != account.id)) members.add(account);
  members.sort((a, b) => a.name.compareTo(b.name));
  return members;
}

/// The other cards on the same limit, for naming them on screen.
List<AccountModel> otherCardsOnTheLimit(
  AccountModel account,
  Iterable<AccountModel> accounts,
) =>
    [
      for (final a in limitPoolMembers(account, accounts))
        if (a.id != account.id) a
    ];

/// The sanctioned limit the pool draws on.
///
/// Members are expected to carry the same figure, and the largest is taken
/// rather than the first or the sum: a member left blank or stale must not
/// shrink the pool, and adding the figures would invent credit that was never
/// sanctioned.
double poolLimitOf(Iterable<AccountModel> members) {
  var limit = 0.0;
  for (final m in members) {
    if (m.creditLimit > limit) limit = m.creditLimit;
  }
  return limit;
}

/// What the pool owes in total: every member's own outstanding, added up.
double poolOwed(
  Iterable<AccountModel> members,
  Iterable<TransactionModel> transactions,
) {
  var owed = 0.0;
  for (final m in members) {
    owed += owedOn(m, transactions) ?? 0;
  }
  return owed;
}

/// Credit still free to spend across the pool, or null when no limit is
/// recorded — without one the headroom is genuinely unknown.
double? poolAvailable(
  Iterable<AccountModel> members,
  Iterable<TransactionModel> transactions,
) {
  final limit = poolLimitOf(members);
  if (limit <= 0) return null;
  return limit - poolOwed(members, transactions);
}

/// Share of the pool's limit in use, 0..1, or null when there is no limit.
///
/// This is the figure that matters on a shared limit: a card owing nothing is
/// still against the ceiling if the card beside it has used the lot.
double? poolUtilisation(
  Iterable<AccountModel> members,
  Iterable<TransactionModel> transactions,
) {
  final limit = poolLimitOf(members);
  if (limit <= 0) return null;
  return (poolOwed(members, transactions) / limit).clamp(0.0, 1.0);
}

/// Credit free to spend on [account], counting the pool it draws on.
///
/// For a card standing alone this is its own remaining credit, exactly as
/// before. For a pooled card it is the pool's, because that is what can
/// actually be spent on it.
double? availableCreditFor(
  AccountModel account,
  Iterable<AccountModel> accounts,
  Iterable<TransactionModel> transactions,
) {
  if (!isCreditAccount(account)) return null;
  final members = limitPoolMembers(account, accounts);
  if (members.length == 1) return currentBalanceOf(account, transactions);
  return poolAvailable(members, transactions);
}

/// Every sanctioned limit the user holds, each pool counted once.
///
/// A card borrowed from somebody else is left out. The debt on it is the
/// user's and is counted everywhere debt is counted, but the limit is not
/// theirs to spend against, and adding it here would tell someone they have
/// headroom that the cardholder could withdraw tomorrow.
double totalCreditLimit(Iterable<AccountModel> accounts) {
  final seen = <String>{};
  var total = 0.0;
  for (final a in accounts) {
    if (!isCreditAccount(a) || a.creditLimit <= 0 || !a.isOwnCard) continue;
    final key = limitPoolOf(a);
    if (key == null) {
      total += a.creditLimit;
      continue;
    }
    if (!seen.add(key)) continue;
    total += poolLimitOf(limitPoolMembers(a, accounts));
  }
  return total;
}

/// A label for a pool shared by [account] and [others], or null when it stands
/// alone. Written out in full because it has to read as a sentence on a card.
String? sharedLimitNote(List<AccountModel> others) {
  if (others.isEmpty) return null;
  final names = others.map((a) => a.name).toList();
  final joined = names.length == 1
      ? names.single
      : '${names.take(names.length - 1).join(', ')} and ${names.last}';
  return 'Shares this limit with $joined';
}
