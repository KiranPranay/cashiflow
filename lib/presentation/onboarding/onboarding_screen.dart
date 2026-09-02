import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/category_model.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';

/// One editable income source. The controllers live for as long as the row is
/// on screen, so whatever the user has typed is still readable when they press
/// "Let's Go" — previously a value typed into the form was thrown away unless
/// the user also remembered to tap a separate "+" button.
class _IncomeRow {
  final TextEditingController name;
  final TextEditingController amount;

  _IncomeRow({String name = '', String amount = ''})
      : name = TextEditingController(text: name),
        amount = TextEditingController(text: amount);

  bool get isFilled => name.text.trim().isNotEmpty;
  double get value => double.tryParse(amount.text.trim()) ?? 0.0;

  void dispose() {
    name.dispose();
    amount.dispose();
  }
}

/// One editable account. Same rationale as [_IncomeRow].
class _AccountRow {
  final String id;
  final TextEditingController name;
  final TextEditingController balance;
  final TextEditingController creditLimit;
  String type;

  _AccountRow({required this.id})
      : type = 'Bank',
        name = TextEditingController(),
        balance = TextEditingController(),
        creditLimit = TextEditingController();

  bool get isFilled => name.text.trim().isNotEmpty;

  AccountModel toModel() {
    final bal = double.tryParse(balance.text.trim()) ?? 0.0;
    final limit = double.tryParse(creditLimit.text.trim()) ?? 0.0;
    return AccountModel(
      id: id,
      name: name.text.trim(),
      type: type,
      // A card's debt is carried as a negative balance.
      balance: openingBalanceFromInput(type, bal),
      // The figure entered here is the account's balance before any
      // transaction; everything shown later is derived from it.
      openingBalance: openingBalanceFromInput(type, bal),
      openingBalanceDate: DateTime.now(),
      creditLimit: limit,
      iconName: type == 'Credit' ? 'credit_card' : 'account_balance',
    );
  }

  void dispose() {
    name.dispose();
    balance.dispose();
    creditLimit.dispose();
  }
}

class OnboardingScreen extends ConsumerStatefulWidget {
  const OnboardingScreen({super.key});

  @override
  ConsumerState<OnboardingScreen> createState() => _OnboardingScreenState();
}

class _OnboardingScreenState extends ConsumerState<OnboardingScreen> {
  final PageController _pageController = PageController();
  int _currentPage = 0;
  bool _isLoading = false;

  final TextEditingController _holderNameCtrl = TextEditingController();
  final List<_IncomeRow> _incomes = [_IncomeRow(name: 'Primary Salary')];
  late final List<_AccountRow> _accounts = [_newAccountRow()];

  _AccountRow _newAccountRow() =>
      _AccountRow(id: 'acc_${DateTime.now().microsecondsSinceEpoch}');

  @override
  void dispose() {
    _pageController.dispose();
    _holderNameCtrl.dispose();
    for (final r in _incomes) {
      r.dispose();
    }
    for (final r in _accounts) {
      r.dispose();
    }
    super.dispose();
  }

  void _nextPage() {
    if (_currentPage < 2) {
      _pageController.nextPage(
          duration: const Duration(milliseconds: 300), curve: Curves.easeInOut);
    } else {
      _finishOnboarding();
    }
  }

  Future<void> _finishOnboarding() async {
    setState(() => _isLoading = true);

    // Read straight off the live controllers, so anything visible on screen is
    // saved whether or not the user tapped an "add" button.
    final accounts = [
      for (final row in _accounts)
        if (row.isFilled) row.toModel()
    ];
    final incomes = <String, double>{
      for (final row in _incomes)
        if (row.isFilled) row.name.text.trim(): row.value
    };

    // 1. Accounts first, so the id stored on settings always resolves.
    final accountRepo = ref.read(accountRepositoryProvider);
    for (final acc in accounts) {
      await accountRepo.addAccount(acc);
    }

    // 2. Default categories — only seed ones that don't already exist, so a
    //    re-run of onboarding never overwrites a category the user has edited.
    final catRepo = ref.read(categoryRepositoryProvider);
    final existingCategories = await catRepo.watchCategories().first;
    final existingIds = existingCategories.map((c) => c.id).toSet();
    const defaults = [
      ('cat_1', 'Food & Dining', 'Expense', 'restaurant', 0xFFFF5252),
      ('cat_2', 'Shopping', 'Expense', 'shopping_bag', 0xFF448AFF),
      ('cat_3', 'Transport', 'Expense', 'directions_car', 0xFFFFB300),
      ('cat_4', 'Bills & Utilities', 'Expense', 'bolt', 0xFF00B0FF),
      ('cat_5', 'Salary', 'Income', 'account_balance_wallet', 0xFF00E676),
    ];
    for (final (id, name, type, icon, color) in defaults) {
      if (existingIds.contains(id)) continue;
      await catRepo.addCategory(CategoryModel(
          id: id, name: name, type: type, iconName: icon, colorHex: color));
    }

    // 3. Settings last, merged onto whatever is already stored so an existing
    //    engine choice or cleanup timestamp survives.
    final settingsRepo = ref.read(userSettingsRepositoryProvider);
    final existing = await settingsRepo.getSettings();
    final holder = _holderNameCtrl.text.trim();
    await settingsRepo.saveSettings(
      (existing ?? UserSettingsModel()).copyWith(
        expectedIncomes: incomes,
        // Null rather than a dangling 'default' id when no account was added.
        baseBankAccountId: accounts.isNotEmpty ? accounts.first.id : null,
        accountHolderName: holder.isNotEmpty ? holder : null,
        onboardingCompleted: true,
      ),
    );

    if (mounted) context.go('/');
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SafeArea(
        child: _isLoading
            ? const Center(child: CircularProgressIndicator())
            : Column(
                children: [
                  Expanded(
                    child: PageView(
                      controller: _pageController,
                      physics: const NeverScrollableScrollPhysics(),
                      onPageChanged: (i) => setState(() => _currentPage = i),
                      children: [
                        _IncomeStep(
                          holderName: _holderNameCtrl,
                          rows: _incomes,
                          onAdd: () => setState(() => _incomes.add(_IncomeRow())),
                          onRemove: (row) => setState(() {
                            _incomes.remove(row);
                            row.dispose();
                          }),
                        ),
                        _BankStep(
                          rows: _accounts,
                          onAdd: () => setState(() => _accounts.add(_newAccountRow())),
                          onRemove: (row) => setState(() {
                            _accounts.remove(row);
                            row.dispose();
                          }),
                          onTypeChanged: (row, t) => setState(() => row.type = t),
                        ),
                        const _FinishStep(),
                      ],
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(24.0),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        if (_currentPage > 0)
                          TextButton(
                            onPressed: () => _pageController.previousPage(
                                duration: const Duration(milliseconds: 300),
                                curve: Curves.easeInOut),
                            child: const Text('Back'),
                          )
                        else
                          const SizedBox.shrink(),
                        FilledButton(
                          onPressed: _nextPage,
                          child: Text(_currentPage == 2 ? 'Let\'s Go' : 'Next'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

// ----------------------------------------------------------------------
// Step 1: Who you are + expected incomes
// ----------------------------------------------------------------------
class _IncomeStep extends StatelessWidget {
  final TextEditingController holderName;
  final List<_IncomeRow> rows;
  final VoidCallback onAdd;
  final void Function(_IncomeRow) onRemove;

  const _IncomeStep({
    required this.holderName,
    required this.rows,
    required this.onAdd,
    required this.onRemove,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(child: Image.asset('assets/logo.png', height: 100)),
          const SizedBox(height: 24),
          Text('Expected Income',
              style: Theme.of(context)
                  .textTheme
                  .headlineMedium
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text(
            'Declare your expected monthly income sources (Salary, Freelance, etc.) '
            'to set baseline savings goals.',
          ),
          const SizedBox(height: 24),
          TextField(
            controller: holderName,
            textCapitalization: TextCapitalization.words,
            decoration: const InputDecoration(
              labelText: 'Name on your bank accounts',
              helperText: 'Lets us tell your own transfers apart from real income',
              prefixIcon: Icon(Icons.person_outline),
            ),
          ),
          const SizedBox(height: 24),
          for (final row in rows)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Row(
                children: [
                  Expanded(
                    flex: 2,
                    child: TextField(
                      controller: row.name,
                      decoration: const InputDecoration(labelText: 'Source Name'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: TextField(
                      controller: row.amount,
                      keyboardType: TextInputType.number,
                      decoration: const InputDecoration(
                          labelText: 'Amount', prefixText: '₹'),
                    ),
                  ),
                  IconButton(
                    icon: const Icon(Icons.remove_circle_outline,
                        color: Colors.redAccent),
                    onPressed: rows.length > 1 ? () => onRemove(row) : null,
                  ),
                ],
              ),
            ),
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add another source'),
            ),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------
// Step 2: Banks and Cards
// ----------------------------------------------------------------------
class _BankStep extends StatelessWidget {
  final List<_AccountRow> rows;
  final VoidCallback onAdd;
  final void Function(_AccountRow) onRemove;
  final void Function(_AccountRow, String) onTypeChanged;

  const _BankStep({
    required this.rows,
    required this.onAdd,
    required this.onRemove,
    required this.onTypeChanged,
  });

  @override
  Widget build(BuildContext context) {
    return SingleChildScrollView(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text('Accounts',
              style: Theme.of(context)
                  .textTheme
                  .headlineMedium
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          const Text(
              'Add your Bank Accounts and Credit Cards with their current balances.'),
          const SizedBox(height: 24),
          for (final row in rows) ...[
            Card(
              margin: const EdgeInsets.only(bottom: 16),
              child: Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField<String>(
                            initialValue: row.type,
                            items: ['Bank', 'Credit', 'Wallet', 'Cash']
                                .map((t) =>
                                    DropdownMenuItem(value: t, child: Text(t)))
                                .toList(),
                            onChanged: (v) => onTypeChanged(row, v!),
                            decoration:
                                const InputDecoration(labelText: 'Account Type'),
                          ),
                        ),
                        IconButton(
                          icon: const Icon(Icons.remove_circle_outline,
                              color: Colors.redAccent),
                          onPressed: rows.length > 1 ? () => onRemove(row) : null,
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: row.name,
                      textCapitalization: TextCapitalization.words,
                      decoration:
                          const InputDecoration(labelText: 'Account Name'),
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: row.balance,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        prefixText: '₹',
                        labelText: row.type == 'Credit'
                            ? 'Current Outstanding Bill'
                            : 'Current Balance',
                      ),
                    ),
                    if (row.type == 'Credit') ...[
                      const SizedBox(height: 12),
                      TextField(
                        controller: row.creditLimit,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                            prefixText: '₹', labelText: 'Total Credit Limit'),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ],
          Align(
            alignment: Alignment.centerRight,
            child: TextButton.icon(
              onPressed: onAdd,
              icon: const Icon(Icons.add),
              label: const Text('Add Account'),
            ),
          ),
        ],
      ),
    );
  }
}

// ----------------------------------------------------------------------
// Step 3: Finish
// ----------------------------------------------------------------------
class _FinishStep extends StatelessWidget {
  const _FinishStep();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24.0),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          Image.asset('assets/logo.png', height: 120),
          const SizedBox(height: 24),
          const Icon(Icons.check_circle_outline,
              size: 60, color: Colors.greenAccent),
          const SizedBox(height: 24),
          Text('All Set!',
              style: Theme.of(context)
                  .textTheme
                  .headlineLarge
                  ?.copyWith(fontWeight: FontWeight.bold)),
          const SizedBox(height: 12),
          const Text(
            'We will track your payments via notifications and flag them for your '
            'review. No more manual data entry or double scanning!',
            textAlign: TextAlign.center,
            style: TextStyle(fontSize: 16),
          ),
        ],
      ),
    );
  }
}
