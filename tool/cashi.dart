/// Cashi Flow from the terminal.
///
/// Entering a loan by hand means a dozen taps, a date picker and a screenshot
/// after each one to check nothing landed in the wrong field. That is fine
/// once. It is not fine for four loans off four statements, and every one of
/// those taps is a chance to put 7305 into the instalment box.
///
/// So this drives the data directly. The app keeps everything in Hive boxes
/// under its private directory; this copies them off the phone, edits them
/// with the app's own models and adapters — so a malformed record cannot be
/// written in the first place — and copies them back.
///
/// It deliberately does NOT open a door in the app. A debug receiver or a
/// deeplink would be a way into a live financial app that outlives the one
/// afternoon it was needed for. Everything here runs on this machine, over a
/// cable, against a debuggable build.
///
/// Usage:
///   dart run tool/cashi.dart pull                 copy the boxes off the phone
///   dart run tool/cashi.dart show loans           print a box as JSON
///   dart run tool/cashi.dart apply changes.json   edit the local copy
///   dart run tool/cashi.dart push                 copy the boxes back
///
/// Both halves stop the app first. That is not politeness: the app holds the
/// boxes open, and a box written underneath it is a box its next save throws
/// away — and in the other direction, a payment captured between the pull and
/// the push would be overwritten by the older copy going back. push also
/// refuses outright if the phone's boxes moved since the pull, so that race
/// cannot be lost quietly. pull always keeps a timestamped backup.
library;

import 'dart:convert';
import 'dart:io';

import 'package:hive/hive.dart';

import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/reversals.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';

const _package = 'com.weberq.cashiflow';
const _appDir = 'app_flutter';

/// The boxes the app opens, by name. Every one is pulled and pushed together:
/// a half-copied set is a set where a loan can point at an account that is not
/// there yet.
const _boxes = [
  'transactions_v2',
  'accounts',
  'categories',
  'user_settings',
  'loans',
];

/// Where the working copy lives. Untracked on purpose — it is somebody's real
/// money, not source.
Directory get _work => Directory('.devicedata');

Future<void> main(List<String> args) async {
  if (args.isEmpty) {
    _usage();
    exit(64);
  }
  try {
    switch (args.first) {
      case 'pull':
        await _pull(keepRunning: args.contains('--keep-running'));
      case 'show':
        await _show(args.skip(1).toList());
      case 'reversals':
        await _reversals(fix: args.contains('--fix'));
      case 'rotate':
        await _rotate(
          rate: double.tryParse(_option(args, '--rate') ?? '') ?? 2.0,
          on: _option(args, '--on'),
          apply: args.contains('--apply'),
        );
      case 'apply':
        if (args.length < 2) _fail('apply needs a JSON file.');
        await _apply(args[1]);
      case 'push':
        await _push(force: args.contains('--force'));
      case 'help':
      case '--help':
      case '-h':
        _usage();
      default:
        _fail('Unknown command "${args.first}".');
    }
  } on _ToolError catch (e) {
    stderr.writeln('x ${e.message}');
    exit(1);
  }
  exit(0);
}

void _usage() {
  stdout.writeln('''
Cashi Flow, from the terminal.

  pull                    stop the app, copy its boxes into .devicedata/
      --keep-running      leave the app up; for a read-only look, never
                          before a push
  show <box>              print a box as JSON; default "loans"
      --find <text>       only rows whose title, note or bank text contains
                          it, case ignored; transactions_v2 only
      --limit <n>          stop after n rows; transactions_v2 only
  reversals               list charges the merchant put straight back
      --fix               mark both lines so neither counts
  rotate                  the month's rotation charge on every card held by
                          somebody else, worked out from what each owes now
      --rate <percent>    what the rotator takes; 2 unless said otherwise
      --on <YYYY-MM-DD>   the day to date it; today unless said otherwise
      --apply             write the charges; without it nothing is changed
  apply <file.json>       upsert loans, create or patch accounts and
                          categories, and refile transactions
  push                    stop the app, copy the boxes back, leave it stopped
      --force             push even though the phone changed since the pull,
                          throwing away whatever it recorded in between

Boxes: ${_boxes.join(', ')}

A changes file looks like:
{
  "loans": [
    {"id": "saison-a", "name": "Personal loan", "lender": "Credit Saison",
     "principal": 18949, "annualInterestRate": 22.99, "emiAmount": 1783,
     "tenureMonths": 12, "startDate": "2027-01-03"}
  ],
  "accounts": [
    {"id": "1788345297718", "statementDay": 20}
  ]
}

Loans are upserted whole, by id. Accounts are patched: only the fields named
are touched, because an account carries a ledger's worth of meaning and this
should never be the thing that quietly resets an opening balance.''');
}

// ---------------------------------------------------------------- the phone

Future<void> _pull({bool keepRunning = false}) async {
  _requireDevice();
  // Stopped, so the boxes are flushed and still when they are read, and so
  // nothing the app records afterwards is lost when the copy goes back.
  if (keepRunning) {
    stdout.writeln('- app left running: this copy is for looking at, not for '
        'pushing back');
  } else {
    await _run('adb', ['shell', 'am', 'force-stop', _package]);
    stdout.writeln('- app stopped');
  }
  await _work.create(recursive: true);
  final stamp = DateTime.now()
      .toIso8601String()
      .replaceAll(RegExp(r'[:.]'), '-')
      .substring(0, 19);
  final backup = Directory('.devicedata/backup-$stamp');
  await backup.create(recursive: true);

  for (final box in _boxes) {
    final bytes = await _runBytes(
        'adb', ['exec-out', 'run-as', _package, 'cat', '$_appDir/$box.hive']);
    if (bytes.isEmpty) {
      stdout.writeln('- $box.hive is empty on the phone, skipped');
      continue;
    }
    await File('${_work.path}/$box.hive').writeAsBytes(bytes);
    await File('${backup.path}/$box.hive').writeAsBytes(bytes);
    stdout.writeln('v $box.hive  ${bytes.length} bytes');
  }
  // Which backup this working copy came from, so push can tell whether the
  // phone has moved on since.
  await File('${_work.path}/pulled-from.txt').writeAsString(backup.path);

  stdout.writeln('\nWorking copy: ${_work.path}');
  stdout.writeln('Backup:       ${backup.path}');
}

Future<void> _push({bool force = false}) async {
  _requireDevice();
  if (!_work.existsSync()) _fail('Nothing to push. Run pull first.');

  // The app holds these boxes open and writes them on its own schedule. Push
  // underneath a running app and the next thing it saves wins.
  await _run('adb', ['shell', 'am', 'force-stop', _package]);
  stdout.writeln('- app stopped');

  if (!force) await _refuseIfPhoneMovedOn();

  for (final box in _boxes) {
    final file = File('${_work.path}/$box.hive');
    if (!file.existsSync()) continue;
    const staging = '/data/local/tmp';
    await _run('adb', ['push', file.path, '$staging/$box.hive']);
    await _run('adb',
        ['shell', 'run-as', _package, 'cp', '$staging/$box.hive', '$_appDir/$box.hive']);
    await _run('adb', ['shell', 'rm', '-f', '$staging/$box.hive']);
    stdout.writeln('v $box.hive  ${file.lengthSync()} bytes');
  }
  stdout.writeln('\nPushed. The app is stopped — start it to see the change.');
}

/// Stop if the phone's boxes are not the ones that were pulled.
///
/// Between a pull and a push the app may have caught a payment, and pushing
/// the older copy back would erase it without a word. The transaction box is
/// the one this really guards: it is the one that grows on its own.
Future<void> _refuseIfPhoneMovedOn() async {
  final marker = File('${_work.path}/pulled-from.txt');
  if (!marker.existsSync()) {
    _fail('I cannot tell which pull this working copy came from. '
        'Pull again, re-apply, then push.');
  }
  final backup = Directory((await marker.readAsString()).trim());
  if (!backup.existsSync()) {
    _fail('The backup from that pull is gone: ${backup.path}. '
        'Pull again, re-apply, then push.');
  }

  final moved = <String>[];
  for (final box in _boxes) {
    final asPulled = File('${backup.path}/$box.hive');
    if (!asPulled.existsSync()) continue;
    final now = await _runBytes(
        'adb', ['exec-out', 'run-as', _package, 'cat', '$_appDir/$box.hive']);
    final then = await asPulled.readAsBytes();
    if (now.length != then.length ||
        !List.generate(now.length, (i) => now[i] == then[i]).every((x) => x)) {
      moved.add(box);
    }
  }
  if (moved.isEmpty) return;
  _fail('The phone has changed since the pull: ${moved.join(', ')}.\n'
      'Pushing now would throw that away. Pull again, re-apply your changes, '
      'then push — or pass --force if you meant to overwrite it.');
}

void _requireDevice() {
  final out = Process.runSync('adb', ['devices']).stdout.toString();
  final devices = out
      .split('\n')
      .skip(1)
      .where((l) => l.trim().endsWith('device'))
      .toList();
  if (devices.isEmpty) _fail('No device. Plug the phone in and allow debugging.');
  if (devices.length > 1) {
    _fail('More than one device attached; unplug the others.');
  }
}

// ----------------------------------------------------------------- the data

Future<Box<T>> _open<T>(String name) async {
  Hive.init(_work.path);
  if (!Hive.isAdapterRegistered(0)) {
    Hive
      ..registerAdapter(TransactionModelAdapter())
      ..registerAdapter(AccountModelAdapter())
      ..registerAdapter(CategoryModelAdapter())
      ..registerAdapter(UserSettingsModelAdapter())
      ..registerAdapter(LoanModelAdapter());
  }
  return Hive.openBox<T>(name);
}

Future<void> _show(List<String> args) async {
  _requireWorkingCopy();
  final box = args.isEmpty || args.first.startsWith('--') ? 'loans' : args.first;
  switch (box) {
    case 'loans':
      final b = await _open<LoanModel>('loans');
      _print([for (final l in b.values) _loanToJson(l)]);
    case 'accounts':
      final b = await _open<AccountModel>('accounts');
      _print([for (final a in b.values) _accountToJson(a)]);
    case 'categories':
      final b = await _open<CategoryModel>('categories');
      _print([for (final c in b.values) _categoryToJson(c)]);
    case 'user_settings':
      final b = await _open<UserSettingsModel>('user_settings');
      _print([
        for (final s in b.values)
          {
            'id': s.id,
            'accountHolderName': s.accountHolderName,
            'baseBankAccountId': s.baseBankAccountId,
            'localAiBackend': s.localAiBackend,
            'serviceChargeRate': s.serviceChargeRate,
            // Deliberately not printed: the API key.
          }
      ]);
    case 'transactions_v2':
      final b = await _open<TransactionModel>('transactions_v2');
      final find = _option(args, '--find')?.toLowerCase();
      final limit = int.tryParse(_option(args, '--limit') ?? '');
      if (find == null && limit == null) {
        // The whole box is 1,300-odd rows of somebody's spending; printing it
        // unasked buries whatever you came to look at. Narrow it first.
        _print({'count': b.length, 'hint': 'pass --find <text> or --limit <n>'});
        return;
      }
      final rows = [
        for (final t in b.values)
          if (find == null || _mentions(t, find)) t
      ]..sort((a, c) => a.timestamp.compareTo(c.timestamp));
      _print({
        'matched': rows.length,
        'transactions': [
          for (final t in limit == null ? rows : rows.take(limit))
            _transactionToJson(t)
        ],
      });
    default:
      _fail('No box called "$box". One of: ${_boxes.join(', ')}');
  }
}

/// Lists, and with --fix marks, charges that were put straight back.
///
/// The capture path catches these as the notification arrives. This is for
/// rows recorded before it did, and for statement imports, which land all at
/// once rather than one notification at a time.
///
/// Only pairs sharing a reference number are offered. A match on the amount
/// alone is also what a same-day refund looks like, and hiding one of those
/// would lose both a real payment and the real money coming back.
Future<void> _reversals({required bool fix}) async {
  _requireWorkingCopy();
  final box = await _open<TransactionModel>('transactions_v2');
  final pairs = reversalsIn(box.values);

  if (pairs.isEmpty) {
    stdout.writeln('No charge-and-reversal pairs left to mark.');
    return;
  }

  var marked = 0;
  for (final pair in pairs) {
    final done = pair.charge.isSelfTransfer && pair.credit.isSelfTransfer;
    stdout.writeln('${done ? ' ' : fix ? '~' : '+'} '
        '${_day(pair.charge.timestamp)} '
        '${pair.charge.amount.toStringAsFixed(2)} '
        '${pair.charge.title}'
        '${done ? '  [already marked]' : ''}');
    if (!fix || done) continue;
    for (final row in [pair.charge, pair.credit]) {
      await box.put(
        row.id,
        row.copyWith(isSelfTransfer: true, description: kReversalNote),
      );
    }
    marked++;
  }

  stdout.writeln('');
  stdout.writeln(fix
      ? '$marked pair(s) marked in the working copy. Run push to send them.'
      : '${pairs.length} pair(s) found. Run with --fix to mark them.');
}

Future<void> _apply(String path) async {
  _requireWorkingCopy();
  final file = File(path);
  if (!file.existsSync()) _fail('No such file: $path');
  final root = jsonDecode(await file.readAsString());
  if (root is! Map<String, dynamic>) _fail('The changes file must be an object.');

  var touched = 0;

  final loans = root['loans'];
  if (loans is List) {
    final box = await _open<LoanModel>('loans');
    for (final raw in loans) {
      if (raw is! Map<String, dynamic>) _fail('Each loan must be an object.');
      final loan = _loanFromJson(raw);
      final existed = box.containsKey(loan.id);
      await box.put(loan.id, loan);
      stdout.writeln(
          '${existed ? '~' : '+'} loan ${loan.id}  ${loan.name} / ${loan.lender}');
      touched++;
    }
    await box.flush();
  }

  final accounts = root['accounts'];
  if (accounts is List) {
    final box = await _open<AccountModel>('accounts');
    for (final raw in accounts) {
      if (raw is! Map<String, dynamic>) _fail('Each account must be an object.');
      // No id at all means a new account. A missing id is the only way to
      // ask for one, so an id with a typo in it cannot quietly create a
      // second copy of a card that already exists.
      if (!raw.containsKey('id')) {
        final made = _newAccount(raw, _freeAccountId(box));
        await box.put(made.id, made);
        stdout.writeln('+ account ${made.id}  ${made.name}'
            '${_accountNote(made)}');
        touched++;
        continue;
      }
      final id = raw['id'];
      if (id is! String) _fail('An account patch needs its "id".');
      final current = box.get(id);
      if (current == null) _fail('No account with id "$id" on the phone.');
      await box.put(id, _patchAccount(current, raw));
      stdout.writeln('~ account $id  ${current.name}');
      touched++;
    }
    await box.flush();
  }

  final categories = root['categories'];
  if (categories is List) {
    final box = await _open<CategoryModel>('categories');
    for (final raw in categories) {
      if (raw is! Map<String, dynamic>) {
        _fail('Each category must be an object.');
      }
      // No id means a new category. Spelled this way round because the
      // alternative — creating whatever id was not found — turns a typo in an
      // id into a silent duplicate of a category that already exists.
      final id = raw.containsKey('id') ? raw['id'] : _freeCategoryId(box);
      if (id is! String) _fail('A category\'s "id" must be a string.');
      final current = box.get(id) ??
          (raw.containsKey('id')
              ? _fail('No category with id "$id" on the phone.')
              : CategoryModel(
                  id: id,
                  name: raw['name'] as String? ??
                      _fail('A new category needs a "name".'),
                  type: raw['type'] as String? ??
                      _fail('A new category needs a "type".'),
                  iconName: 'label',
                  colorHex: 0xFF00E676,
                ));
      final existed = box.containsKey(id);
      final next = _patchCategory(current, raw);
      await box.put(id, next);
      stdout.writeln('${existed ? '~' : '+'} category $id  '
          '${current.name.trim()} -> ${next.name}${_categoryNote(next)}');
      touched++;
    }
    await box.flush();
  }

  // Only the category and the self-transfer flag move. Everything else about
  // a recorded payment — the amount, the date, the type, the account — is what
  // the bank actually said happened, and a filing mistake is no reason to let
  // a script rewrite it. Those corrections belong in the app, one at a time,
  // with the row in view.
  //
  // The flag is safe to set from here because balances do not consult it:
  // signedAmountFor moves the account by the amount and the type alone. All
  // it changes is whether the row counts as spending or earning, which is the
  // whole point — one move between two of your own accounts arrives as two
  // separate rows, and counted as they stand it is reported as money spent
  // and the same money earned.
  final transactions = root['transactions'];
  if (transactions is List) {
    final box = await _open<TransactionModel>('transactions_v2');
    final names = {
      for (final c in (await _open<CategoryModel>('categories')).values)
        c.id: c.name
    };
    for (final raw in transactions) {
      if (raw is! Map<String, dynamic>) {
        _fail('Each transaction must be an object.');
      }
      final id = raw['id'];
      if (id is! String) _fail('A transaction patch needs its "id".');
      final sets = raw.keys.where((k) => k != 'id').toSet();
      if (sets.isEmpty ||
          !sets.every((k) => k == 'categoryId' || k == 'isSelfTransfer')) {
        _fail('A transaction patch may only set "categoryId" or '
            '"isSelfTransfer".');
      }
      final current = box.get(id);
      if (current == null) _fail('No transaction with id "$id" on the phone.');

      var next = current;
      final notes = <String>[];
      if (raw.containsKey('categoryId')) {
        final to = raw['categoryId'];
        // copyWith reads null as "leave it alone", so clearing a category is
        // not something this can express. Say so rather than appear to do it.
        if (to is! String) {
          _fail('"categoryId" must name a category; clearing one is a job for '
              'the app, not this tool.');
        }
        if (!names.containsKey(to)) {
          _fail('No category with id "$to" on the phone.');
        }
        final was = names[current.categoryId] ?? current.categoryId ?? 'none';
        notes.add('$was -> ${names[to]}');
        next = next.copyWith(categoryId: to);
      }
      if (raw.containsKey('isSelfTransfer')) {
        final flag = raw['isSelfTransfer'];
        if (flag is! bool) _fail('"isSelfTransfer" must be true or false.');
        notes.add(flag ? 'between your own accounts' : 'not a self transfer');
        next = next.copyWith(isSelfTransfer: flag);
      }
      await box.put(id, next);
      stdout.writeln('~ payment ${_day(current.timestamp)} '
          '${current.amount} ${current.title.trim()}  ${notes.join(' · ')}');
      touched++;
    }
    await box.flush();
  }

  final settings = root['settings'];
  if (settings is Map<String, dynamic>) {
    final box = await _open<UserSettingsModel>('user_settings');
    final current = box.get('settings');
    if (current == null) _fail('No settings record on the phone.');
    var next = current;
    if (settings.containsKey('serviceChargeRate')) {
      final rate = (settings['serviceChargeRate'] as num?)?.toDouble();
      next = next.copyWith(
          serviceChargeRate: rate, clearServiceChargeRate: rate == null);
    }
    await box.put('settings', next);
    stdout.writeln('~ settings  charge rate -> '
        '${next.serviceChargeRate ?? 'none'}');
    await box.flush();
    touched++;
  }

  if (touched == 0) {
    stdout.writeln('Nothing to do: no "loans", "accounts", "categories", '
        '"transactions" or "settings" in $path.');
  } else {
    stdout.writeln('\n$touched record(s) changed in the working copy. '
        'Run push to send them.');
  }
}

void _requireWorkingCopy() {
  if (!_work.existsSync()) _fail('No working copy. Run pull first.');
}

// ------------------------------------------------------------------ mapping

Map<String, dynamic> _loanToJson(LoanModel l) => {
      'id': l.id,
      'name': l.name,
      'lender': l.lender,
      'principal': l.principal,
      'annualInterestRate': l.annualInterestRate,
      'emiAmount': l.emiAmount,
      'tenureMonths': l.tenureMonths,
      'startDate': _day(l.startDate),
      'accountId': l.accountId,
      'outstandingOverride': l.outstandingOverride,
      'outstandingAsOf': l.outstandingAsOf == null ? null : _day(l.outstandingAsOf!),
      'closed': l.closed,
      'notes': l.notes,
    };

LoanModel _loanFromJson(Map<String, dynamic> j) {
  String need(String key) {
    final v = j[key];
    if (v is! String || v.trim().isEmpty) _fail('Loan needs a "$key".');
    return v.trim();
  }

  double number(String key, {double fallback = 0}) {
    final v = j[key];
    if (v == null) return fallback;
    if (v is num) return v.toDouble();
    _fail('"$key" must be a number, not ${v.runtimeType}.');
  }

  return LoanModel(
    id: need('id'),
    name: need('name'),
    lender: (j['lender'] as String?)?.trim() ?? '',
    principal: number('principal'),
    annualInterestRate: number('annualInterestRate'),
    emiAmount: number('emiAmount'),
    tenureMonths: (j['tenureMonths'] as num?)?.toInt() ?? 0,
    startDate: _date(j['startDate'], 'startDate'),
    accountId: j['accountId'] as String?,
    outstandingOverride:
        j['outstandingOverride'] == null ? null : number('outstandingOverride'),
    outstandingAsOf: j['outstandingAsOf'] == null
        ? null
        : _date(j['outstandingAsOf'], 'outstandingAsOf'),
    closed: j['closed'] == true,
    notes: j['notes'] as String?,
  );
}

Map<String, dynamic> _accountToJson(AccountModel a) => {
      'id': a.id,
      'name': a.name,
      'type': a.type,
      'openingBalance': a.openingBalance,
      'creditLimit': a.creditLimit,
      'limitGroup': a.limitGroup,
      'statementDay': a.statementDay,
    };

/// An id no category is using yet.
///
/// The app stamps new categories with the clock in milliseconds. A file that
/// adds four of them runs well inside one millisecond, so the raw clock hands
/// out the same id four times and three of the categories quietly vanish into
/// the first. Stepping past what is taken costs nothing and cannot collide.
String _freeCategoryId(Box<CategoryModel> box) {
  var n = DateTime.now().millisecondsSinceEpoch;
  while (box.containsKey(n.toString())) {
    n++;
  }
  return n.toString();
}

/// The value after `name` on the command line, or null when it is absent.
/// The id of the category rotation charges are filed under.
///
/// Looked up by name rather than hard-coded by id so the command works on a
/// phone where the category was created separately, and fails loudly rather
/// than filing real money under a guess.
const _rotationChargeCategory = 'Card rotation charges';

/// This month's rotation charge on every card somebody else holds.
///
/// A card being rotated is paid off by swiping it and handing the cash
/// straight back to the bank. The rotator keeps a percentage, and when that
/// percentage is not paid in cash it is drawn on the same card — so the
/// outstanding does not stay still, it grows by the charge every cycle. The
/// ledger can only show that if the charge is written down, which is what
/// this does: one expense per card, on the card, for its share.
///
/// Worked out from what each card owes *now* rather than from a stored
/// figure, because the charge compounds: last month's charge is part of this
/// month's balance and so is itself charged on.
///
/// Nothing is written without --apply, and a card already charged in the
/// month being dated is skipped. Running it twice is the obvious way to do
/// real damage here, and the obvious mistake to make.
Future<void> _rotate({
  required double rate,
  String? on,
  required bool apply,
}) async {
  if (rate <= 0 || rate > 100) _fail('--rate must be a percentage above 0.');
  final when = on == null ? DateTime.now() : DateTime.tryParse(on);
  if (when == null) _fail('--on must be a date like 2027-01-31.');

  final accounts = await _open<AccountModel>('accounts');
  final categories = await _open<CategoryModel>('categories');
  final txBox = await _open<TransactionModel>('transactions_v2');
  final all = txBox.values.toList();

  final category = categories.values.firstWhere(
    (c) => c.name.trim().toLowerCase() == _rotationChargeCategory.toLowerCase(),
    orElse: () => _fail('No "$_rotationChargeCategory" category on the phone. '
        'Make it first, and mark it as a charge for handling money.'),
  );

  final held = [
    for (final a in accounts.values)
      if (!a.isOwnCard && a.type == 'Credit' && a.creditLimit > 0) a
  ]..sort((a, b) => a.name.compareTo(b.name));
  if (held.isEmpty) {
    stdout.writeln('No cards held by anybody else. Nothing to charge.');
    return;
  }

  var total = 0.0;
  var written = 0;
  for (final card in held) {
    // the app's own derivation, so the terminal and the screen agree
    final owed = owedOn(card, all) ?? 0;
    final charge = (owed * rate / 100 * 100).round() / 100;
    final already = all.any((t) =>
        t.accountId == card.id &&
        t.categoryId == category.id &&
        t.status != 'cancelled' &&
        t.timestamp.year == when.year &&
        t.timestamp.month == when.month);
    if (already) {
      stdout.writeln('- ${card.name.padRight(24)} '
          'already charged in ${when.year}-${_two(when.month)}, left alone');
      continue;
    }
    total += charge;
    stdout.writeln('${apply ? '+' : ' '} ${card.name.padRight(24)} '
        'owes ${owed.toStringAsFixed(2).padLeft(10)} '
        '-> charge ${charge.toStringAsFixed(2).padLeft(8)} '
        '-> owes ${(owed + charge).toStringAsFixed(2).padLeft(10)}'
        '${(card.heldBy ?? '').isEmpty ? '' : '  [${card.heldBy}]'}');
    if (!apply) continue;
    final id = 'rotation-${card.id}-${when.year}${_two(when.month)}';
    await txBox.put(
      id,
      TransactionModel(
        id: id,
        amount: charge,
        timestamp: DateTime(when.year, when.month, when.day, 12),
        title: '${rate.toStringAsFixed(rate == rate.roundToDouble() ? 0 : 2)}% '
            'rotation charge',
        type: 'Expense',
        accountId: card.id,
        categoryId: category.id,
        description: 'Charged for rotating this card and drawn on the card '
            'itself, so the outstanding goes up by it.',
      ),
    );
    written++;
  }
  await txBox.flush();

  stdout.writeln('');
  stdout.writeln('${held.length} card(s) held by somebody else; '
      '${rate.toStringAsFixed(2)}% comes to ${total.toStringAsFixed(2)}.');
  stdout.writeln(apply
      ? '$written charge(s) written to the working copy. Run push to send them.'
      : 'Nothing was changed. Pass --apply to write these.');
}

String _two(int n) => n.toString().padLeft(2, '0');

String? _option(List<String> args, String name) {
  final at = args.indexOf(name);
  if (at < 0) return null;
  if (at + 1 >= args.length) _fail('$name needs a value.');
  return args[at + 1];
}

/// Everything a row says about itself, searched together: the bank's own words
/// live in two or three different fields depending on how the row arrived.
bool _mentions(TransactionModel t, String needle) => [
      t.title,
      t.description,
      t.rawNotificationText,
    ].any((s) => s != null && s.toLowerCase().contains(needle));

Map<String, dynamic> _transactionToJson(TransactionModel t) => {
      'id': t.id,
      'date': t.timestamp.toIso8601String().substring(0, 10),
      'amount': t.amount,
      'type': t.type,
      'status': t.status,
      'title': t.title,
      'description': t.description,
      'accountId': t.accountId,
      'categoryId': t.categoryId,
      'isSelfTransfer': t.isSelfTransfer,
    };

Map<String, dynamic> _categoryToJson(CategoryModel c) => {
      'id': c.id,
      'name': c.name,
      'type': c.type,
      'isPassThrough': c.isPassThrough,
      'isServiceCharge': c.isServiceCharge,
      'handlingGroup': c.handlingGroup,
      'expectedRate': c.expectedRate,
    };

/// A short tail for the log line, so a run that quietly changes how a
/// category's money is counted says so on screen.
String _categoryNote(CategoryModel c) {
  final where = c.handlingGroup == null ? '' : ', ${c.handlingGroup}';
  final rate = c.expectedRate == null ? '' : ' @ ${c.expectedRate}%';
  if (c.isServiceCharge) return '  [charges for handling$where$rate]';
  if (c.isPassThrough) return '  [only passes through$where$rate]';
  return '';
}

/// Only the fields named in [patch] move, the same way accounts are patched:
/// a category carries a colour and an icon the user chose, and a rename should
/// not quietly reset either.
CategoryModel _patchCategory(CategoryModel current, Map<String, dynamic> patch) {
  var next = current;
  if (patch.containsKey('name')) {
    next = next.copyWith(name: (patch['name'] as String).trim());
  }
  if (patch.containsKey('type')) {
    next = next.copyWith(type: (patch['type'] as String).trim());
  }
  if (patch.containsKey('isPassThrough')) {
    next = next.copyWith(isPassThrough: patch['isPassThrough'] as bool);
  }
  if (patch.containsKey('isServiceCharge')) {
    next = next.copyWith(isServiceCharge: patch['isServiceCharge'] as bool);
  }
  // These two are nullable, and null means "clear it" rather than "leave it",
  // which is why they do not go through copyWith.
  if (patch.containsKey('handlingGroup') || patch.containsKey('expectedRate')) {
    final group = patch.containsKey('handlingGroup')
        ? (patch['handlingGroup'] as String?)?.trim()
        : next.handlingGroup;
    final rate = patch.containsKey('expectedRate')
        ? (patch['expectedRate'] as num?)?.toDouble()
        : next.expectedRate;
    next = next.withHandling(
      passesThrough: next.isPassThrough,
      holdsCharges: next.isServiceCharge,
      group: (group == null || group.isEmpty) ? null : group,
      rate: rate,
    );
  }
  return next;
}

/// Only the fields named in [patch] move. Everything else on the account —
/// above all its opening balance, which every displayed figure is derived
/// from — is left exactly as the phone had it.
String _freeAccountId(Box<AccountModel> box) {
  var n = DateTime.now().millisecondsSinceEpoch;
  while (box.containsKey(n.toString())) {
    n++;
  }
  return n.toString();
}

/// A new account from a changes file.
///
/// "balance" is deliberately not accepted: it is the legacy stored total that
/// nothing reads any more. What a new account needs is its opening balance,
/// and for a card that is the credit still available — a card drawn to its
/// limit opens at zero, and `owedOn` works the debt out from the limit.
AccountModel _newAccount(Map<String, dynamic> raw, String id) {
  final name = raw['name'];
  final type = raw['type'];
  if (name is! String || name.trim().isEmpty) {
    _fail('A new account needs a "name".');
  }
  if (type is! String || !_accountTypes.contains(type)) {
    _fail('A new account needs a "type", one of: ${_accountTypes.join(', ')}.');
  }
  final opening = (raw['openingBalance'] as num?)?.toDouble() ?? 0;
  return AccountModel(
    id: id,
    name: name.trim(),
    type: type,
    balance: opening,
    openingBalance: opening,
    openingBalanceDate: raw['openingBalanceDate'] == null
        ? null
        : DateTime.parse(raw['openingBalanceDate'] as String),
    creditLimit: (raw['creditLimit'] as num?)?.toDouble() ?? 0,
    limitGroup: (raw['limitGroup'] as String?)?.trim(),
    statementDay: (raw['statementDay'] as num?)?.toInt(),
    heldBy: (raw['heldBy'] as String?)?.trim(),
    dueDay: (raw['dueDay'] as num?)?.toInt(),
  );
}

const _accountTypes = ['Bank', 'Credit', 'Wallet', 'Cash'];

/// A short tail for the log line, so a card says what it owes on creation
/// rather than only what it has left.
String _accountNote(AccountModel a) {
  if (a.type != 'Credit' || a.creditLimit <= 0) return '';
  final owed = a.creditLimit - a.openingBalance;
  final who = (a.heldBy ?? '').trim();
  return '  [limit ${a.creditLimit.toStringAsFixed(0)}, '
      'owing ${owed.toStringAsFixed(0)}'
      "${who.isEmpty ? '' : ', $who\'s card'}"
      "${a.dueDay == null ? '' : ', due on the ${a.dueDay}'}]";
}

AccountModel _patchAccount(AccountModel current, Map<String, dynamic> patch) {
  var next = current;
  if (patch.containsKey('name')) {
    next = next.copyWith(name: (patch['name'] as String).trim());
  }
  if (patch.containsKey('creditLimit')) {
    next = next.copyWith(creditLimit: (patch['creditLimit'] as num).toDouble());
  }
  if (patch.containsKey('openingBalance')) {
    next = next.copyWith(
        openingBalance: (patch['openingBalance'] as num).toDouble());
  }
  // These are nullable, and null here means "clear it" rather than "leave
  // it", which is why they do not go through copyWith.
  if (patch.containsKey('limitGroup')) {
    next = next.copyWithLimitGroup((patch['limitGroup'] as String?)?.trim());
  }
  if (patch.containsKey('statementDay')) {
    next = next.copyWithStatementDay((patch['statementDay'] as num?)?.toInt());
  }
  if (patch.containsKey('heldBy')) {
    next = next.copyWithHeldBy((patch['heldBy'] as String?)?.trim());
  }
  if (patch.containsKey('dueDay')) {
    next = next.copyWithDueDay((patch['dueDay'] as num?)?.toInt());
  }
  return next;
}

String _day(DateTime d) => '${d.year.toString().padLeft(4, '0')}-'
    '${d.month.toString().padLeft(2, '0')}-'
    '${d.day.toString().padLeft(2, '0')}';

DateTime _date(Object? value, String key) {
  if (value is! String) _fail('"$key" must be a date like 2027-01-03.');
  final parsed = DateTime.tryParse(value);
  if (parsed == null) _fail('"$key" is not a date I can read: $value');
  // Dates in this app are days, not instants; a stray time zone on one of
  // them is how an instalment lands a day early.
  return DateTime(parsed.year, parsed.month, parsed.day);
}

// ------------------------------------------------------------------ process

void _print(Object? value) =>
    stdout.writeln(const JsonEncoder.withIndent('  ').convert(value));

Future<void> _run(String exe, List<String> args) async {
  final r = await Process.run(exe, args);
  if (r.exitCode != 0) {
    _fail('$exe ${args.join(' ')}\n${r.stderr}'.trim());
  }
}

Future<List<int>> _runBytes(String exe, List<String> args) async {
  final r = await Process.run(exe, args, stdoutEncoding: null);
  if (r.exitCode != 0) _fail('$exe ${args.join(' ')}\n${r.stderr}'.trim());
  return r.stdout as List<int>;
}

class _ToolError implements Exception {
  _ToolError(this.message);
  final String message;
}

Never _fail(String message) => throw _ToolError(message);
