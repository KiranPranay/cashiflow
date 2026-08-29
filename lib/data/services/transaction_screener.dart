import 'dart:convert';

import 'package:google_generative_ai/google_generative_ai.dart';

import 'package:cashi_flow/core/notification_rules.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';

/// Single place to swap the Gemini model.
///
/// NOTE: `gemini-2.5-flash-lite` (used previously) now returns HTTP 404
/// "no longer available to new users" for newly-issued keys, so every AI call
/// silently failed. `gemini-3.5-flash-lite` is the current cheap tier.
const String kGeminiModel = 'gemini-3.5-flash-lite';

/// How many notifications to screen per request when draining the queue.
/// Keeps the backlog to a couple of calls instead of one call per item.
const int kScreenBatchSize = 20;

/// What the AI concluded about one notification.
class ScreenedItem {
  /// AI veto. False means "this is not a completed money movement" — the item
  /// is dropped and never reaches the ledger.
  final bool isTransaction;

  /// Short justification, surfaced in logs and kept on the transaction so the
  /// review UI can explain why something was captured.
  final String reason;

  final double? amount;

  /// 'Expense' or 'Income'.
  final String? direction;

  /// Cleaned counterparty name, e.g. "Swiggy Instamart".
  final String? merchant;

  /// Resolved account id, or null when the AI could not match one.
  final String? accountId;

  /// Resolved category id, or null when the AI could not match one.
  final String? categoryId;

  final String? reference;

  /// True when both sides of the payment belong to the user (bank to own
  /// wallet, self-UPI). These are recorded as 'Transfer' so they do not
  /// inflate both income and expenses.
  final bool selfTransfer;

  const ScreenedItem({
    required this.isTransaction,
    this.reason = '',
    this.amount,
    this.direction,
    this.merchant,
    this.accountId,
    this.categoryId,
    this.reference,
    this.selfTransfer = false,
  });

  factory ScreenedItem.fromJson(Map<String, dynamic> j) {
    String? str(String k) {
      final v = j[k];
      if (v == null) return null;
      final s = v.toString().trim();
      if (s.isEmpty || s.toLowerCase() == 'unknown' || s.toLowerCase() == 'null') {
        return null;
      }
      return s;
    }

    final dir = str('direction');
    return ScreenedItem(
      isTransaction: j['isTransaction'] == true,
      reason: (j['reason'] ?? '').toString(),
      amount: (j['amount'] is num) ? (j['amount'] as num).toDouble() : null,
      direction: (dir == 'Income' || dir == 'Expense') ? dir : null,
      merchant: str('merchant'),
      accountId: str('accountId'),
      categoryId: str('categoryId'),
      reference: str('reference'),
      selfTransfer: j['selfTransfer'] == true,
    );
  }
}

/// One notification handed to the screener.
class ScreenRequest {
  final String rawTitle;
  final String rawText;

  const ScreenRequest(this.rawTitle, this.rawText);

  String get combined => normalizeNotificationText('$rawTitle $rawText');
}

/// Screens notifications with Gemini: vetoes anything that is not a completed
/// money movement, and enriches the survivors with a clean merchant name plus
/// the user's own account and category ids.
///
/// The deterministic pass in [notification_rules] runs first and drops obvious
/// promos for free; this class only ever sees what survived that gate.
class TransactionScreener {
  final String apiKey;
  final String userName;

  TransactionScreener({required this.apiKey, this.userName = ''});

  String _buildPrompt(
    List<ScreenRequest> items,
    List<AccountModel> accounts,
    List<CategoryModel> categories,
  ) {
    final accountsJson = jsonEncode(
        accounts.map((a) => {'id': a.id, 'name': a.name.trim(), 'type': a.type}).toList());
    final categoriesJson = jsonEncode(
        categories.map((c) => {'id': c.id, 'name': c.name, 'type': c.type}).toList());
    final who = userName.isNotEmpty ? ' The user is $userName.' : '';

    final body = StringBuffer();
    for (var i = 0; i < items.length; i++) {
      body.writeln('--- item $i ---');
      body.writeln(items[i].combined);
    }

    return '''
You screen Android notifications for a personal finance app.$who

For EACH numbered item decide whether it records a REAL money movement that has
ALREADY happened on one of the user's own accounts. Judge every item strictly on
its own text — never mark an item as not-a-transaction just because another item
looks similar; duplicates are handled elsewhere.

REJECT (isTransaction=false):
- Marketing, promos, offers, cashback teasers, discount codes, vouchers
  ("earn cashback", "get up to X cashback", "your cashback is waiting")
- Loan or credit pre-approvals, eligibility limits, "pre-approved limit"
- Bill and EMI reminders for something due in the FUTURE ("due on", "bill ready")
- OTP messages — the payment has not completed yet
- Balance, holding or portfolio statements; informational-only messages
- Newsletters, chat or group messages, news headlines, event invitations
- Autopay/UPI mandate creation or setup confirmations (no money moved yet)

ACCEPT (isTransaction=true) ONLY when money actually moved: debited, credited,
spent, sent, received, withdrawn, paid, added to a wallet, or a completed
purchase or bill payment. This includes cashback, a refund or interest that has
ALREADY been credited to an account or wallet — the test is whether the money
has landed, not what it was called.

For accepted items also return:
- amount: the money that actually moved (number)
- direction: "Expense" (money left the user) or "Income" (money arrived)
- merchant: clean counterparty name in Title Case, no dates, refs or URLs
- accountId: best match from Accounts using the bank name or masked digits in
  the text; use "unknown" if nothing matches
- categoryId: best match from Categories; use "unknown" if nothing fits. Only
  use a Salary category for an actual salary or payroll credit.
- reference: UPI ref / UTR / txn id if present, else ""
- selfTransfer: true when BOTH sides are the user's own accounts or wallets
  (e.g. the sender name is the user themself, or a bank-to-own-wallet top-up)
- reason: at most 8 words justifying the decision

Accounts: $accountsJson
Categories: $categoriesJson

Return ONLY a JSON array with one object per item, in the same order:
[{"i":0,"isTransaction":true,"amount":0,"direction":"Expense","merchant":"","accountId":"unknown","categoryId":"unknown","reference":"","selfTransfer":false,"reason":""}]

ITEMS:
$body''';
  }

  /// Screens up to [kScreenBatchSize] notifications in one request.
  ///
  /// Returns a list positionally aligned with [items]. Returns null when the
  /// call fails entirely, which tells the caller to fall back to the local
  /// deterministic verdict rather than dropping the user's data.
  Future<List<ScreenedItem>?> screen(
    List<ScreenRequest> items,
    List<AccountModel> accounts,
    List<CategoryModel> categories,
  ) async {
    if (items.isEmpty) return const [];
    try {
      final model = GenerativeModel(
        model: kGeminiModel,
        apiKey: apiKey,
        generationConfig: GenerationConfig(
          temperature: 0,
          responseMimeType: 'application/json',
        ),
      );

      final response = await model.generateContent(
        [Content.text(_buildPrompt(items, accounts, categories))],
      );

      final text = (response.text ?? '')
          .replaceAll('```json', '')
          .replaceAll('```', '')
          .trim();
      if (text.isEmpty) return null;

      final decoded = jsonDecode(text);
      if (decoded is! List) return null;

      // Index by the model's own "i" when present so a dropped or reordered
      // element cannot shift every subsequent item's verdict.
      final byIndex = <int, ScreenedItem>{};
      for (var pos = 0; pos < decoded.length; pos++) {
        final entry = decoded[pos];
        if (entry is! Map) continue;
        final map = entry.map((k, v) => MapEntry(k.toString(), v));
        final i = (map['i'] is num) ? (map['i'] as num).toInt() : pos;
        if (i < 0 || i >= items.length) continue;
        byIndex[i] = ScreenedItem.fromJson(map);
      }

      return List<ScreenedItem>.generate(
        items.length,
        // A missing verdict must not silently delete the notification, so an
        // unscreened item stays a transaction and lands in the review inbox.
        (i) => byIndex[i] ?? const ScreenedItem(isTransaction: true, reason: 'unscreened'),
      );
    } catch (e) {
      print('AI screening failed: $e');
      return null;
    }
  }
}
