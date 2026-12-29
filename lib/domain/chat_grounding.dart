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
const int kChatMatchedRows = 12;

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

/// Payments whose own words overlap [question].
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

  final scored = <({double score, DateTime at, Map<String, dynamic> row})>[];
  for (final tx in snapshot.transactions) {
    if (!isVisible(tx)) continue;
    final text = '${tx.title} ${tx.description ?? ''}'.trim();
    if (text.isEmpty) continue;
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

/// Assembles everything the model is allowed to know for this turn.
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

  out.writeln('TODAY: ${_day(asOf)}. All amounts are in $kCurrency.');

  // ── what is held ────────────────────────────────────────────────────────
  final balances = getAccountBalances(snapshot, names: names);
  queries.add(balances.query);
  out.writeln('\nACCOUNTS');
  for (final row in (balances.body['accounts'] as List).cast<Map>()) {
    final type = row['type'];
    final available = _money(row['balance_available']);
    if (type == 'Credit') {
      out.writeln('- ${row['name']} (credit card): '
          '${_money(row['owed'])} owed, $available still available');
    } else {
      out.writeln('- ${row['name']} ($type): $available');
    }
  }
  final totals = (balances.body['totals'] as Map?) ?? const {};
  out.writeln('Cash and bank together: ${_money(totals['cash_and_bank'])}');
  out.writeln('Owed on all cards: ${_money(totals['owed_on_cards'])}');
  if (totals['net_worth'] != null) {
    out.writeln('Net of everything: ${_money(totals['net_worth'])}');
  }
  final waiting = totals['awaiting_review'];
  if (waiting != null && (waiting as num) != 0) {
    out.writeln('Still unconfirmed and not counted above: ${_money(waiting)}');
  }

  // ── what falls due ──────────────────────────────────────────────────────
  final emis = getUpcomingEmis(snapshot, withinDays: horizonDays, names: names);
  queries.add(emis.query);
  final instalments =
      (emis.body['loan_instalments'] as List?)?.cast<Map>() ?? const [];
  out.writeln('\nDUE WITHIN $horizonDays DAYS');
  if (instalments.isEmpty) {
    out.writeln('- nothing recorded');
  } else {
    for (final row in instalments) {
      out.writeln('- ${row['name']}: ${_money(row['amount'])} '
          'on ${_onlyDate(row['due_on'])}');
    }
  }

  final dues = getCreditCardDues(snapshot, names: names);
  queries.add(dues.query);
  final cards = (dues.body['cards'] as List?)?.cast<Map>() ?? const [];
  final dated = [for (final c in cards) if (c['next_due'] != null) c];
  if (dated.isNotEmpty) {
    out.writeln('\nCARD BILLS');
    for (final card in dated) {
      out.writeln('- ${card['name']}: ${_money(card['owed'])} owed, '
          'next bill due ${_onlyDate(card['next_due'])}');
    }
  }

  // ── how the months went ─────────────────────────────────────────────────
  out.writeln('\nRECENT MONTHS');
  var cursor = DateTime(asOf.year, asOf.month);
  for (var i = 0; i < months; i++) {
    final answer = getMonthlyExpenses(snapshot, cursor);
    if (i == 0) queries.add(answer.query);
    final body = answer.body;
    final partial = body['complete'] == false ? ' (month not finished)' : '';
    out.writeln('- ${body['month']}: spent ${_money(body['spent'])}, '
        'received ${_money(body['earned'])}$partial');
    final byCategory =
        (body['by_category'] as List?)?.cast<Map>() ?? const <Map>[];
    for (final row in byCategory.take(i == 0 ? 6 : 3)) {
      out.writeln('    ${row['name']}: ${_money(row['amount'])}');
    }
    cursor = DateTime(cursor.year, cursor.month - 1);
  }

  // ── payments this question seems to be about ────────────────────────────
  final matched = transactionsMatching(snapshot, question);
  if (matched.isNotEmpty) {
    queries.add('search_transactions');
    out.writeln('\nPAYMENTS MATCHING THE QUESTION');
    for (final row in matched) {
      final counted = row['counts_as_spending'] == false
          ? ' [moved between accounts, not spending]'
          : '';
      out.writeln('- ${_onlyDate(row['date'])}: ${row['title']} '
          '${_money(row['amount'])} on ${row['account']}$counted');
    }
  }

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
