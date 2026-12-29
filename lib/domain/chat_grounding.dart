/// Giving the assistant the figures before it is asked anything.
///
/// ## Why nothing here asks the model to choose a query
///
/// The obvious design is a router: show the model the five query names, let it
/// pick one, run it, feed back the result. It was not built that way, because
/// of what was already measured on this phone. Against 67 real notifications a
/// 0.5B model answered "is this a payment?" with yes every single time,
/// adverts included — see `local_ai.dart`. A router is that same kind of
/// question. When it guesses wrong the assistant does not say something
/// slightly off; it answers a question nobody asked, from figures about
/// something else, and sounds completely certain doing it.
///
/// So the choosing is done here, in Dart, by arithmetic that cannot be wrong
/// in an interesting way. Every turn is handed the same compact briefing —
/// balances, what is owed on cards, what falls due soon, the last few months —
/// because that is a kilobyte or so and it answers most of what anybody asks a
/// finance app. Questions about particular payments additionally get the rows
/// whose own words overlap the question, matched with the same lexical
/// machinery as [recall].
///
/// That leaves the model one job: put supplied figures into a sentence. It is
/// the narrowest task available, which is the shape these models do hold up
/// on, and it is the difference between an assistant that is sometimes wrong
/// about arithmetic and one that cannot be — every number it is given came out
/// of the same code the screens are drawn from.
library;

import 'package:cashi_flow/domain/ai_queries.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/chat_memory.dart';
import 'package:cashi_flow/domain/models/chat_message_model.dart';

/// How many months of totals the briefing carries.
///
/// Three covers "this month", "last month" and "the month before", which is
/// the span people actually compare. More is more tokens for an answer that is
/// rarely wanted, and the figures are all still in the app.
const int kChatBriefingMonths = 3;

/// How far ahead the briefing looks for things falling due.
const int kChatHorizonDays = 30;

/// Most matching payments quoted for one question.
///
/// Enough to answer "what did I spend at X" and to show the pattern; few
/// enough that a common word cannot fill the whole context with rows.
const int kChatMatchedRows = 6;

/// How alike a payment's own words and the question must be before the payment
/// is quoted.
///
/// Titles are short, so their vectors are sparse and a genuine merchant match
/// scores well. Lower than this and every row with a common word is dragged
/// in; higher and a merchant named in passing is missed.
const double kChatMatchFloor = 0.18;

/// The figures handed to the model for one turn, and where they came from.
class ChatFacts {
  const ChatFacts({
    required this.briefing,
    required this.queries,
    required this.asOf,
    this.matchedRows = 0,
  });

  /// The whole thing, rendered for a prompt.
  final String briefing;

  /// Which queries were consulted, newest naming first. Stored on the answer so
  /// a figure can be traced back rather than taken on trust.
  final List<String> queries;

  final DateTime asOf;

  /// How many individual payments were quoted, if any.
  final int matchedRows;

  String get source => queries.join(', ');
}

String _money(Object? v) {
  if (v == null) return 'unknown';
  final d = v is num ? v.toDouble() : double.tryParse('$v');
  if (d == null) return 'unknown';
  return d.toStringAsFixed(2);
}

/// Trims an ISO timestamp down to its date.
///
/// The queries return a full timestamp because a machine reading JSON wants
/// one. In a prompt it is noise the model has to look past, and every one of
/// those characters is budget spent on nothing.
String _onlyDate(Object? iso) {
  final s = '${iso ?? ''}';
  return s.length >= 10 ? s.substring(0, 10) : s;
}

String _day(DateTime d) =>
    '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

/// Words that say nothing about *which* payment, inside a finance app.
///
/// "How much do I owe on my cards?" matched DISTRICT MOVIES, "explore card
/// offers" and four Amazon Cashback rows on the real ledger, purely on the
/// word "card" and some shared letters. None of them had anything to do with
/// the question, and each one cost prompt budget and gave the model something
/// irrelevant to answer from.
///
/// Separate from [kChatStopWords], which is about grammar. These are words
/// that are perfectly meaningful and simply not distinguishing here: every
/// other row in a ledger is a payment on a card from a bank.
const Set<String> kLedgerCommonWords = {
  'account', 'accounts', 'amount', 'balance', 'bank', 'bill', 'bills',
  'card', 'cards', 'cash', 'credit', 'debit', 'due', 'emi', 'expense',
  'expenses', 'money', 'owe', 'owed', 'paid', 'pay', 'payment',
  'payments', 'rs', 'rupees', 'spend', 'spending', 'spent', 'total',
  'transaction', 'transactions', 'transfer', 'inr',
  // Asking words and quantities. "how much did I spend" names nothing, and
  // "much" was getting through as though it did.
  'much', 'many', 'tell', 'show', 'give', 'about', 'each', 'every',
  'anything', 'everything', 'something', 'average', 'altogether',
  // Time. Which month is answered from the briefing, not by matching a row.
  'today', 'yesterday', 'week', 'weeks', 'month', 'months', 'year', 'years',
  'days', 'recently', 'lately', 'since', 'during', 'between',
};

/// Distinguishing words in [text]: long enough to mean something, and not
/// vocabulary that every row shares.
Set<String> distinctiveWords(String text) => {
      for (final word in text.toLowerCase().split(RegExp(r'[^a-z0-9]+')))
        if (word.length >= 4 &&
            !kChatStopWords.contains(word) &&
            !kLedgerCommonWords.contains(word))
          word,
    };

/// Whether two texts name the same thing, allowing for an ending.
///
/// A shared prefix of four characters covers grocery/groceries and
/// swiggy/swiggys without letting two words match on their letters alone.
bool _namesTheSameThing(Set<String> a, Set<String> b) {
  for (final x in a) {
    for (final y in b) {
      if (x == y) return true;
      final shorter = x.length <= y.length ? x : y;
      final longer = x.length <= y.length ? y : x;
      if (shorter.length >= 4 && longer.startsWith(shorter)) return true;
    }
  }
  return false;
}

/// Payments whose own words overlap [question].
///
/// Two gates, not one. The vector says how alike the wording is; the word
/// check says they are alike *about something in particular*. Similarity alone
/// let generic finance vocabulary through, and a payment quoted for no reason
/// is worse than one left out — the model answers from what it is given.
///
/// Matches against the title and the user's note, not the raw notification —
/// that never leaves the phone and is not in the allowlist. Rows come back in
/// the same shape the exports use, so the redaction is the one already tested.
List<Map<String, dynamic>> transactionsMatching(
  FinancialSnapshot snapshot,
  String question, {
  int limit = kChatMatchedRows,
  double floor = kChatMatchFloor,
}) {
  final target = embed(question);
  if (target.every((x) => x == 0)) return const [];
  final asked = distinctiveWords(question);
  // Nothing in the question names anything in particular, so it is a question
  // about the whole picture and no individual payment belongs in the answer.
  if (asked.isEmpty) return const [];

  final scored = <({double score, DateTime at, Map<String, dynamic> row})>[];
  for (final tx in snapshot.transactions) {
    if (!isVisible(tx)) continue;
    final text = '${tx.title} ${tx.description ?? ''}'.trim();
    if (text.isEmpty) continue;
    if (!_namesTheSameThing(asked, distinctiveWords(text))) continue;
    final score = similarity(target, embed(text));
    if (score < floor) continue;
    scored.add((
      score: score,
      at: tx.timestamp,
      row: transactionRow(
        tx,
        accounts: snapshot.accountsById,
        categories: snapshot.categoriesById,
        rules: snapshot.rules,
      ),
    ));
  }
  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    return byScore != 0 ? byScore : b.at.compareTo(a.at);
  });
  return [for (final s in scored.take(limit)) s.row];
}

/// Most account lines spelled out before the rest are summarised.
///
/// Measured on the real ledger: fifteen accounts, six loans and three months
/// of category breakdowns came to 1370 tokens, and Tara Core spent 44 seconds
/// on the prompt before it could emit a single word — on a phone whose
/// low-memory killer then took the engine down mid-prefill. Prefill is the
/// cost here, not generation, and prefill is paid per token of prompt.
const int kChatMaxAccountLines = 8;

/// Categories listed for the current month. Older months get totals only.
const int kChatMaxCategories = 4;

/// Instalments and card bills listed before the rest become a count.
const int kChatMaxDueLines = 5;

/// Assembles everything the model is allowed to know for this turn.
///
/// Deliberately terse. Every line costs prefill time the person waits through,
/// so an account sitting at zero, a category worth eleven rupees and a card
/// with nothing on it are all left out — they are in the app, and the
/// assistant says so rather than reciting them.
ChatFacts factsFor(
  FinancialSnapshot snapshot,
  String question, {
  AiNamePolicy names = AiNamePolicy.named,
  int months = kChatBriefingMonths,
  int horizonDays = kChatHorizonDays,
}) {
  final out = StringBuffer();
  final queries = <String>[];
  final asOf = snapshot.asOf;

  out.writeln('TODAY: ${_day(asOf)}. Amounts in $kCurrency.');

  // ── what is held ────────────────────────────────────────────────────────
  final balances = getAccountBalances(snapshot, names: names);
  queries.add(balances.query);
  final rows = (balances.body['accounts'] as List).cast<Map>();

  // Totals first: they answer more questions than the itemisation does, and
  // they are four lines rather than fifteen.
  final totals = (balances.body['totals'] as Map?) ?? const {};
  out.writeln('\nTOTALS');
  out.writeln('- cash and bank: ${_money(totals['cash_and_bank'])}');
  out.writeln('- owed on all cards: ${_money(totals['owed_on_cards'])}');
  if (totals['net_worth'] != null) {
    out.writeln('- net of everything: ${_money(totals['net_worth'])}');
  }
  final waiting = totals['awaiting_review'];
  if (waiting is num && waiting != 0) {
    out.writeln('- unconfirmed, not in the above: ${_money(waiting)}');
  }

  // Only accounts with something in or on them. A row reading 0.00 teaches the
  // model nothing and costs the same as one that does.
  bool interesting(Map row) {
    final available = (row['balance_available'] as num?)?.toDouble() ?? 0;
    final owed = (row['owed'] as num?)?.toDouble() ?? 0;
    return available.abs() >= 1 || owed.abs() >= 1;
  }

  final shown = rows.where(interesting).toList();
  final hidden = rows.length - shown.length;
  if (shown.isNotEmpty) {
    out.writeln('\nACCOUNTS');
    for (final row in shown.take(kChatMaxAccountLines)) {
      if (row['type'] == 'Credit') {
        out.writeln('- ${row['name']}: ${_money(row['owed'])} owed');
      } else {
        out.writeln('- ${row['name']}: ${_money(row['balance_available'])}');
      }
    }
    final overflow = shown.length - kChatMaxAccountLines;
    if (overflow > 0) out.writeln('- and $overflow more, in the app');
  }
  if (hidden > 0) out.writeln('- ($hidden other accounts are at zero)');

  // ── what falls due ──────────────────────────────────────────────────────
  final emis = getUpcomingEmis(snapshot, withinDays: horizonDays, names: names);
  queries.add(emis.query);
  final instalments =
      (emis.body['loan_instalments'] as List?)?.cast<Map>() ?? const [];
  out.writeln('\nDUE WITHIN $horizonDays DAYS');
  if (instalments.isEmpty) {
    out.writeln('- nothing recorded');
  } else {
    for (final row in instalments.take(kChatMaxDueLines)) {
      out.writeln('- ${row['name']}: ${_money(row['amount'])} '
          'on ${_onlyDate(row['due_on'])}');
    }
    final overflow = instalments.length - kChatMaxDueLines;
    if (overflow > 0) out.writeln('- and $overflow more instalments');
    final committed = emis.body['committed_total'];
    if (committed != null) {
      out.writeln('- total falling due: ${_money(committed)}');
    }
  }

  // Cards with nothing owed need no bill date.
  final dues = getCreditCardDues(snapshot, names: names);
  queries.add(dues.query);
  final owing = [
    for (final c in (dues.body['cards'] as List?)?.cast<Map>() ?? const <Map>[])
      if (c['next_due'] != null && ((c['owed'] as num?)?.toDouble() ?? 0) >= 1) c
  ];
  if (owing.isNotEmpty) {
    out.writeln('\nCARD BILLS');
    for (final card in owing.take(kChatMaxDueLines)) {
      out.writeln('- ${card['name']}: ${_money(card['owed'])} '
          'due ${_onlyDate(card['next_due'])}');
    }
    final overflow = owing.length - kChatMaxDueLines;
    if (overflow > 0) out.writeln('- and $overflow more cards with a bill');
  }

  // ── how the months went ─────────────────────────────────────────────────
  out.writeln('\nRECENT MONTHS');
  var cursor = DateTime(asOf.year, asOf.month);
  for (var i = 0; i < months; i++) {
    final answer = getMonthlyExpenses(snapshot, cursor);
    if (i == 0) queries.add(answer.query);
    final body = answer.body;
    final partial = body['complete'] == false ? ' (so far)' : '';
    out.writeln('- ${body['month']}: spent ${_money(body['spent'])}, '
        'in ${_money(body['earned'])}$partial');
    // Only the month in progress is broken down. The others are there to
    // compare against, and a comparison needs a total, not a breakdown.
    if (i == 0) {
      final byCategory =
          (body['by_category'] as List?)?.cast<Map>() ?? const <Map>[];
      for (final row in byCategory.take(kChatMaxCategories)) {
        out.writeln('    ${row['name']}: ${_money(row['amount'])}');
      }
    }
    cursor = DateTime(cursor.year, cursor.month - 1);
  }

  // ── payments this question seems to be about ────────────────────────────
  final matched = transactionsMatching(snapshot, question);
  if (matched.isNotEmpty) {
    queries.add('search_transactions');
    out.writeln('\nPAYMENTS MATCHING THE QUESTION');
    for (final row in matched) {
      final counted = row['counts_as_spending'] == false ? ' [not spending]' : '';
      out.writeln('- ${_onlyDate(row['date'])} ${row['title']} '
          '${_money(row['amount'])}$counted');
    }
  }

  out.writeln('\nAnything not listed above is still in the app; say so rather '
      'than guessing at it.');

  return ChatFacts(
    briefing: out.toString().trimRight(),
    queries: queries,
    asOf: asOf,
    matchedRows: matched.length,
  );
}

/// What the model is told before it sees the conversation.
///
/// The instructions are blunt and repeated because the failure that matters is
/// a confident invented figure. A model that says "I do not have that" is
/// useful; one that produces a plausible number for a card it was told nothing
/// about has done real harm, because the whole point of this app is that the
/// figures are right.
String systemPromptFor(ChatFacts facts) => '''
You are the assistant inside Cashi Flow, a personal finance app. You are
answering the person whose money this is.

Answer ONLY from the figures below. They were produced by the app itself and
are correct as of ${_day(facts.asOf)}.

Rules:
- Never invent or estimate a figure. If the answer is not in the figures below,
  say you do not have it and name what you would need.
- Quote amounts exactly as given. Do not re-add or re-calculate totals that are
  already stated.
- Amounts marked as moved between accounts are not spending. Never add them to
  a spending total.
- A credit card balance is credit still available, not money held.
- Be brief and plain. Two or three sentences unless more is genuinely needed.
- Do not give financial advice or recommend products.

FIGURES
${facts.briefing}
''';

/// How much of the transcript is sent back with the next question.
///
/// Measured in characters because a token count needs the model's own
/// tokeniser, which is on the other side of the bridge. Roughly four
/// characters to a token holds well enough for English, and this is a budget
/// rather than a limit — the cost of being wrong is a slower answer, not a
/// broken one.
const int kChatHistoryBudget = 3000;

/// The most recent turns that fit the budget, oldest first.
///
/// Recent turns go in whole, because a conversation that forgets what was said
/// one message ago is not a conversation. Older ones come back only through
/// [recall], and only when they look relevant.
List<ChatMessageModel> recentForPrompt(
  List<ChatMessageModel> turns, {
  int budget = kChatHistoryBudget,
}) {
  final kept = <ChatMessageModel>[];
  var spent = 0;
  for (final turn in turns.reversed) {
    spent += turn.text.length;
    if (spent > budget && kept.isNotEmpty) break;
    kept.add(turn);
  }
  return kept.reversed.toList();
}

/// Older turns worth putting back in front of the model, as a short note.
///
/// Returns an empty string when nothing scored above the floor, so that no
/// section is added at all rather than an empty heading the model has to
/// interpret.
String recalledNote(
  List<ChatMessageModel> older,
  String question, {
  int limit = 4,
}) {
  final hits = recall(embed(question), older, limit: limit);
  if (hits.isEmpty) return '';
  final out = StringBuffer(
      'Earlier in this conversation, which may or may not be relevant:\n');
  for (final hit in hits.reversed) {
    final who = hit.item.isUser ? 'They asked' : 'You answered';
    out.writeln('- $who: ${hit.item.text}');
  }
  return out.toString().trimRight();
}
