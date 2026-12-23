import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:cashi_flow/core/money.dart';
import 'package:cashi_flow/domain/pass_through.dart';
import 'package:cashi_flow/domain/providers/category_providers.dart';
import 'package:cashi_flow/domain/spending.dart';
import 'package:cashi_flow/presentation/shared/confirm_delete.dart';
import 'package:cashi_flow/domain/balance.dart';
import 'package:cashi_flow/domain/models/account_model.dart';
import 'package:cashi_flow/domain/models/transaction_model.dart';
import 'package:cashi_flow/domain/models/loan_model.dart';
import 'package:cashi_flow/domain/liabilities.dart';
import 'package:cashi_flow/domain/providers/loan_providers.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';
import 'package:cashi_flow/domain/providers/account_providers.dart';
import 'package:cashi_flow/domain/providers/transaction_providers.dart';
import 'package:cashi_flow/domain/providers/user_settings_providers.dart';
import 'package:cashi_flow/domain/shared_limits.dart';
import 'package:cashi_flow/presentation/cards/card_dues_section.dart';
import 'package:cashi_flow/presentation/shared/transaction_editor_dialog.dart';
import 'package:cashi_flow/presentation/shared/last_scanned_label.dart';
import 'package:cashi_flow/data/services/notification_service.dart';

class DashboardScreen extends ConsumerStatefulWidget {
  const DashboardScreen({super.key});

  @override
  ConsumerState<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends ConsumerState<DashboardScreen> {
  @override
  Widget build(BuildContext context) {
    // NOTE: notificationServiceProvider is now initialized at the app root
    // (CashiFlowApp) so listening + queue draining start regardless of which
    // screen opens first. No need to mount it lazily here.
    final accountsAsync = ref.watch(accountsStreamProvider);
    final transactionsAsync = ref.watch(transactionsStreamProvider);
    final settingsAsync = ref.watch(userSettingsStreamProvider);
    // Loans belong on the same line as the cards: they are the same money
    // owed to someone else, and keeping them apart is how a person knows both
    // figures and never the total.
    final loans = ref.watch(loansStreamProvider).value ?? const <LoanModel>[];

    return Scaffold(
      extendBody: true, // required for notched FAB transparent overlay
      body: SafeArea(
        bottom: false,
        // Pull down anywhere on the dashboard to manually trigger a sync.
        child: RefreshIndicator(
          onRefresh: () => ref.read(notificationServiceProvider).syncOfflineQueue(),
          child: CustomScrollView(
          physics: const AlwaysScrollableScrollPhysics(parent: BouncingScrollPhysics()),
          slivers: [
            SliverAppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              pinned: true,
              title: const Text('Dashboard',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
              centerTitle: true,
              actions: [
                IconButton(
                  icon: const Icon(Icons.notifications_outlined),
                  onPressed: () => context.push('/inbox'),
                ),
              ],
            ),

            // Last-scanned indicator (tap to sync). Lives under the title.
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(left: 24, right: 24, bottom: 4),
                child: Align(
                  alignment: Alignment.centerLeft,
                  child: LastScannedLabel(),
                ),
              ),
            ),

            // Hero Dashboard Stack
            SliverToBoxAdapter(
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 8.0),
                child: _buildHeaderDash(
                    accountsAsync, transactionsAsync, settingsAsync, loans),
              ),
            ),
            
            // Inbox Alerts
            SliverToBoxAdapter(
              child: _buildInboxAlert(transactionsAsync),
            ),

            // Accounts Overview (Optional Scroll)
            SliverToBoxAdapter(
              child: _buildAccountsSection(accountsAsync),
            ),

            // What I owe: cards and loans together, with a door into the
            // terms behind them.
            SliverToBoxAdapter(
              child: _buildOwedSection(
                  accountsAsync, transactionsAsync, loans),
            ),

            // Card bills: what the card statements ask for, from Card Ledger.
            const SliverToBoxAdapter(child: CardDuesSection()),

            // Recent Activity Section
            const SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.only(left: 24.0, right: 24, top: 32, bottom: 16),
                child: Text('Recent Activity', 
                  style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
              ),
            ),
            _buildRecentTransactions(transactionsAsync),
            const SliverToBoxAdapter(child: SizedBox(height: 120)), // Padding for bottom nav
          ],
        ),
        ),
      ),
    );
  }

  Widget _buildHeaderDash(
    AsyncValue<List<AccountModel>> accountsAsync, 
    AsyncValue<List<TransactionModel>> transactionsAsync,
    AsyncValue<UserSettingsModel?> settingsAsync,
    List<LoanModel> loans,
  ) {
    return accountsAsync.when(
      data: (accounts) {
        // Balances are derived from the ledger so this figure and the rows
        // behind it can never disagree. Only confirmed transactions count: a
        // capture nobody has checked could be a duplicate or a misread amount,
        // and the headline figure should not be the least-verified number on
        // the screen. What is waiting is disclosed underneath instead.
        final txs = transactionsAsync.value ?? const <TransactionModel>[];
        // A card's balance is unused headroom on someone else's money, not
        // cash the user holds, so it is excluded here and what is owed on the
        // cards is reported on its own line.
        final netWorth = totalBalance(accounts, txs);
        // Everything owed, cards and loans alike.
        final owed = totalOutstanding(liabilitiesFrom(
          accounts: accounts,
          transactions: txs,
          loans: loans,
          asOf: DateTime.now(),
        ));
        final waiting = awaitingReviewTotal(txs, accounts: accounts);

        // Self transfers, card rotations, reconciliation entries and money
        // that only passed through all move balances without being spending or
        // earning; countsAsSpending is the one place that judgement is made,
        // so this agrees with My Spending instead of quietly reporting more.
        final thisMonth = overviewFor(
          txs,
          now: DateTime.now(),
          rules: PassThroughRules.from(
              ref.watch(categoriesStreamProvider).value ?? const []),
        );
        final currentMonthExpenses = thisMonth.spent;
        final currentMonthIncome = thisMonth.earned;

        final isDark = Theme.of(context).brightness == Brightness.dark;

        // Main VISA Card
        return Column(
          children: [
            // Visa Style Card
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(28),
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  colors: [
                    Color(0xFF32363B),
                    Color(0xFF141518),
                  ],
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                ),
                borderRadius: BorderRadius.circular(32),
                boxShadow: [
                  BoxShadow(
                    color: Colors.black.withValues(alpha: isDark ? 0.3 : 0.1),
                    offset: const Offset(0, 8),
                    blurRadius: 24,
                  )
                ],
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      Text('Available balance', 
                        style: TextStyle(color: Colors.white70, fontSize: 16, fontWeight: FontWeight.w500)),
                      Image.asset(
                        'assets/logo.png',
                        height: 32,
                        color: Colors.white,
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text('₹${netWorth.toStringAsFixed(0)}', 
                    style: const TextStyle(
                      color: Colors.white, 
                      fontSize: 42, fontWeight: FontWeight.w800,
                      letterSpacing: -1.0,
                    )),
                  if (owed.abs() >= 0.01) ...[
                    const SizedBox(height: 8),
                    // Tappable: what is owed is a figure people want to open,
                    // not only read, and the loans sit behind the same door.
                    GestureDetector(
                      onTap: () => context.push('/liabilities'),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            '${formatMoney(owed)} owed',
                            style: const TextStyle(
                              color: Colors.white70,
                              fontSize: 13,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          const SizedBox(width: 4),
                          const Icon(Icons.chevron_right,
                              size: 16, color: Colors.white70),
                        ],
                      ),
                    ),
                  ],
                  if (waiting.abs() >= 0.01) ...[
                    const SizedBox(height: 6),
                    Text(
                      '${formatMoney(waiting, signed: true)} found but not '
                      'checked yet',
                      style: const TextStyle(
                        color: Colors.white70,
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                  SizedBox(
                      height: (owed.abs() >= 0.01 || waiting.abs() >= 0.01) ? 20 : 48),
                  GestureDetector(
                    onTap: () => context.push('/transactions'),
                    child: const Text('See details', 
                      style: TextStyle(color: Colors.white, fontSize: 14, fontWeight: FontWeight.w600)),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 16),
            


            // Cash Grid (Income / Expense)
            Row(
              children: [
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF1B5E20).withValues(alpha: 0.2) : const Color(0xFFE8F5E9),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: const BoxDecoration(
                            color: Color(0xFF4CAF50),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.arrow_downward_rounded, color: Colors.white, size: 24),
                        ),
                        const SizedBox(height: 32),
                        Text('₹${currentMonthIncome.toStringAsFixed(2)}', 
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 22, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        Text('Income', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 14)),
                      ],
                    ),
                  ),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Container(
                    padding: const EdgeInsets.all(20),
                    decoration: BoxDecoration(
                      color: isDark ? const Color(0xFF4A148C).withValues(alpha: 0.2) : const Color(0xFFF3E5F5),
                      borderRadius: BorderRadius.circular(24),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Container(
                          padding: const EdgeInsets.all(12),
                          decoration: const BoxDecoration(
                            color: Color(0xFF9C27B0),
                            shape: BoxShape.circle,
                          ),
                          child: const Icon(Icons.arrow_upward_rounded, color: Colors.white, size: 24),
                        ),
                        const SizedBox(height: 32),
                        Text('₹${currentMonthExpenses.toStringAsFixed(2)}', 
                          style: TextStyle(color: Theme.of(context).colorScheme.onSurface, fontSize: 22, fontWeight: FontWeight.w800)),
                        const SizedBox(height: 4),
                        Text('Expense', style: TextStyle(color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6), fontSize: 14)),
                      ],
                    ),
                  ),
                ),
              ],
            )
          ],
        );
      },
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (e, s) => Text('Error: $e'),
    );
  }

  Widget _buildAccountsSection(AsyncValue<List<AccountModel>> accountsAsync) {
    return accountsAsync.when(
      data: (accounts) {
        if (accounts.isEmpty) return const SizedBox.shrink();

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Padding(
              padding: EdgeInsets.only(left: 24.0, right: 24, top: 24, bottom: 12),
              child: Text('Accounts & Cards', style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
            ),
            SizedBox(
              // Tall enough for a card, which carries an extra "owed" line
              // under its figure.
              height: 156,
              child: ListView.builder(
                scrollDirection: Axis.horizontal,
                physics: const BouncingScrollPhysics(),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                itemCount: accounts.length + 1,
                itemBuilder: (context, index) {
                  if (index == accounts.length) return _buildAddAccountCard();
                  final acc = accounts[index];
                  final txs = ref.watch(transactionsStreamProvider).value ??
                      const <TransactionModel>[];
                  return _buildAccountCard(
                    acc,
                    // A card on a shared limit shows the pool's headroom:
                    // its own remaining credit would promise money the card
                    // beside it has already spent.
                    availableCreditFor(acc, accounts, txs) ??
                        displayBalanceOf(acc, txs),
                    shared: otherCardsOnTheLimit(acc, accounts).isNotEmpty,
                  );
                },
              ),
            ),
          ],
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  /// Cards and loans on the dashboard, and the way in to the detail.
  ///
  /// The header already carries an "owed" line, but a figure inside a gradient
  /// reads as a statistic rather than as somewhere to go, so loans stayed
  /// invisible to anyone who had not already found it. This is the section
  /// that says they exist.
  Widget _buildOwedSection(
    AsyncValue<List<AccountModel>> accountsAsync,
    AsyncValue<List<TransactionModel>> transactionsAsync,
    List<LoanModel> loans,
  ) {
    final accounts = accountsAsync.value ?? const <AccountModel>[];
    if (accounts.isEmpty && loans.isEmpty) return const SizedBox.shrink();

    final items = liabilitiesFrom(
      accounts: accounts,
      transactions: transactionsAsync.value ?? const <TransactionModel>[],
      loans: loans,
      asOf: DateTime.now(),
    );
    final total = totalOutstanding(items);
    final monthly = monthlyCommitment(items);
    final soonest = nextDueAmong(items);
    final cardCount =
        items.where((l) => l.kind == LiabilityKind.creditCard).length;
    final loanCount = items.where((l) => l.kind == LiabilityKind.loan).length;
    final scheme = Theme.of(context).colorScheme;

    // "2 cards and 1 loan", and only the halves that exist.
    final parts = <String>[
      if (cardCount > 0) '$cardCount card${cardCount == 1 ? '' : 's'}',
      if (loanCount > 0) '$loanCount loan${loanCount == 1 ? '' : 's'}',
    ];
    final composition = parts.isEmpty ? '' : 'Across ${parts.join(' and ')}';

    // The second line is the one that earns the section: what leaves the
    // account whatever else happens, and when. With no loans on file there is
    // no commitment to state, so it says what the screen is for instead.
    final String detail;
    if (loanCount == 0) {
      detail = 'Add a loan to follow its rate, tenure and EMI here';
    } else if (soonest?.nextDue != null && monthly > 0) {
      detail = '${formatMoney(monthly, withPaise: false)} a month · next due '
          '${formatDay(soonest!.nextDue!)}';
    } else if (monthly > 0) {
      detail = '${formatMoney(monthly, withPaise: false)} a month';
    } else {
      detail = '';
    }

    return Padding(
      padding: const EdgeInsets.only(left: 24, right: 24, top: 24),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Padding(
            padding: EdgeInsets.only(bottom: 12),
            child: Text('What I owe',
                style: TextStyle(fontWeight: FontWeight.w800, fontSize: 20)),
          ),
          InkWell(
            onTap: () => context.push('/liabilities'),
            borderRadius: BorderRadius.circular(20),
            child: Container(
              padding: const EdgeInsets.fromLTRB(20, 18, 12, 18),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(20),
                border: Border.all(color: scheme.outlineVariant),
              ),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          // Paise on a debt of lakhs are noise; the liabilities
                          // screen states it the same way.
                          formatMoney(total, withPaise: false),
                          style: const TextStyle(
                              fontSize: 26, fontWeight: FontWeight.w800),
                        ),
                        if (composition.isNotEmpty) ...[
                          const SizedBox(height: 2),
                          Text(composition,
                              style: TextStyle(
                                  fontSize: 13,
                                  color: scheme.onSurfaceVariant)),
                        ],
                        if (detail.isNotEmpty) ...[
                          const SizedBox(height: 6),
                          Text(detail,
                              style: TextStyle(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w600,
                                  color: scheme.primary)),
                        ],
                      ],
                    ),
                  ),
                  Icon(Icons.chevron_right, color: scheme.onSurfaceVariant),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAccountCard(AccountModel acc, double balance,
      {bool shared = false}) {
    return InkWell(
      onTap: () => context.push('/account/${acc.id}'),
      borderRadius: BorderRadius.circular(24),
      child: Container(
      width: 140,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainerHighest,
        borderRadius: BorderRadius.circular(24),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Icon(acc.type == 'Credit' ? Icons.credit_card : Icons.account_balance_wallet, 
            color: Theme.of(context).colorScheme.primary, size: 28),
          Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(acc.name, style: const TextStyle(fontWeight: FontWeight.w600), maxLines: 1, overflow: TextOverflow.ellipsis),
              const SizedBox(height: 4),
              Text(
                formatMoney(balance, withPaise: false),
                style: TextStyle(
                  fontWeight: FontWeight.w800, 
                  fontSize: 18,
                  // A card in credit is unusual and worth flagging; an ordinary
                  // account in the red likewise.
                  color: balance < 0 ? Theme.of(context).colorScheme.error : null,
                )
              ),
              if (acc.type == 'Credit')
                Text(shared ? 'credit left (shared)' : 'credit left',
                    style: TextStyle(
                      fontSize: 10,
                      height: 1.1,
                      color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6),
                    )),
              const SizedBox(height: 2),
              Text('View statement',
                style: TextStyle(
                  fontSize: 10,
                  color: Theme.of(context).colorScheme.primary,
                  fontWeight: FontWeight.w600,
                )),
            ],
          )
        ],
      ),
      ),
    );
  }

  Widget _buildAddAccountCard() {
    return Container(
      width: 140,
      margin: const EdgeInsets.symmetric(horizontal: 8),
      decoration: BoxDecoration(
        color: Theme.of(context).colorScheme.surfaceContainer,
        borderRadius: BorderRadius.circular(24),
        border: Border.all(color: Theme.of(context).colorScheme.outlineVariant, style: BorderStyle.solid),
      ),
      child: InkWell(
        borderRadius: BorderRadius.circular(24),
        onTap: () {},
        child: const Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(Icons.add_circle_outline, size: 32),
              SizedBox(height: 8),
              Text('Add', style: TextStyle(fontWeight: FontWeight.w600)),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildInboxAlert(AsyncValue<List<TransactionModel>> transactionsAsync) {
    return transactionsAsync.when(
      data: (txs) {
        final pendingCount = txs.where((t) => t.status == 'needs_review').length;
        if (pendingCount == 0) return const SizedBox.shrink();

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 24.0, vertical: 12),
          child: InkWell(
            onTap: () => context.push('/inbox'),
            borderRadius: BorderRadius.circular(24),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 20),
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.errorContainer,
                borderRadius: BorderRadius.circular(24),
              ),
              child: Row(
                children: [
                  Icon(Icons.mark_email_unread, color: Theme.of(context).colorScheme.onErrorContainer),
                  const SizedBox(width: 16),
                  Expanded(
                    child: Text(
                      '$pendingCount ${pendingCount == 1 ? 'payment' : 'payments'} to check',
                      style: TextStyle(color: Theme.of(context).colorScheme.onErrorContainer, fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                  ),
                  Icon(Icons.chevron_right, color: Theme.of(context).colorScheme.onErrorContainer),
                ],
              ),
            ),
          ),
        );
      },
      loading: () => const SizedBox.shrink(),
      error: (_, __) => const SizedBox.shrink(),
    );
  }

  Widget _buildRecentTransactions(AsyncValue<List<TransactionModel>> transactionsAsync) {
    return transactionsAsync.when(
      data: (txs) {
        final regularTxs = txs.where((t) => t.status != 'needs_review').toList()
          ..sort((a, b) => b.timestamp.compareTo(a.timestamp));
        
        final recent = regularTxs.take(10).toList();

        if (recent.isEmpty) {
          return const SliverToBoxAdapter(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(32.0),
                child: Text('No recent activity', style: TextStyle(color: Colors.grey)),
              ),
            ),
          );
        }

        return SliverList(
          delegate: SliverChildBuilderDelegate(
            (context, index) {
              final tx = recent[index];
              return Dismissible(
                key: Key(tx.id),
                direction: DismissDirection.endToStart,
                // Ask before the row disappears; a swipe is easy to do by
                // accident on a scrolling list.
                confirmDismiss: (_) => confirmDelete(
                  context,
                  title: 'Delete this transaction?',
                  message: '"${tx.title}" for ${formatMoney(tx.amount)} will be '
                      'removed from your history, and your balance will change '
                      'to match.',
                ),
                background: Container(
                  alignment: Alignment.centerRight,
                  padding: const EdgeInsets.symmetric(horizontal: 24),
                  margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.error,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.onError),
                ),
                onDismissed: (_) async {
                  final repo = ref.read(transactionRepositoryProvider);

                  // Balances are derived from the ledger, so removing the row
                  // is the whole operation — no reversal bookkeeping to get
                  // wrong, and putting it back restores every balance it
                  // affected.
                  await repo.deleteTransaction(tx.id);

                  if (context.mounted) {
                    showUndoBar(
                      context,
                      message: 'Deleted "${tx.title}".',
                      onUndo: () => repo.addTransaction(tx),
                    );
                  }
                },
                child: Container(
                  margin: const EdgeInsets.symmetric(horizontal: 24, vertical: 6),
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surfaceContainerLowest,
                    borderRadius: BorderRadius.circular(20),
                    boxShadow: [
                      BoxShadow(
                        color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.03),
                        blurRadius: 10,
                        offset: const Offset(0, 4),
                      )
                    ]
                  ),
                  child: ListTile(
                    contentPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 6),
                    onTap: () => showDialog(
                      context: context, 
                      builder: (ctx) => TransactionEditorDialog(tx: tx)
                    ),
                    leading: Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: tx.type == 'Transfer'
                          ? Theme.of(context).colorScheme.secondaryContainer
                          : (tx.type == 'Expense' 
                              ? Theme.of(context).colorScheme.errorContainer 
                              : Theme.of(context).colorScheme.primaryContainer),
                        shape: BoxShape.circle,
                      ),
                      child: Icon(
                        tx.type == 'Transfer' ? Icons.swap_horiz : (tx.type == 'Expense' ? Icons.call_made_rounded : Icons.call_received_rounded),
                        color: tx.type == 'Transfer'
                          ? Theme.of(context).colorScheme.onSecondaryContainer
                          : (tx.type == 'Expense' 
                              ? Theme.of(context).colorScheme.onErrorContainer 
                              : Theme.of(context).colorScheme.onPrimaryContainer),
                        size: 20,
                      ),
                    ),
                    title: Text(tx.title.isNotEmpty ? tx.title : 'Payment', 
                      style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
                    subtitle: Text(
                      '${tx.timestamp.day}/${tx.timestamp.month} • ${TimeOfDay.fromDateTime(tx.timestamp).format(context)} • ${tx.type}',
                      style: TextStyle(fontSize: 12, color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.6)),
                    ),
                    trailing: Text(
                      '₹${tx.amount.toStringAsFixed(0)}',
                      style: TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 16,
                        color: tx.type == 'Transfer' 
                          ? Theme.of(context).colorScheme.onSurface
                          : (tx.type == 'Expense' ? Theme.of(context).colorScheme.onSurface : Theme.of(context).colorScheme.primary),
                      ),
                    ),
                  ),
                ),
              );
            },
            childCount: recent.length,
          ),
        );
      },
      loading: () => const SliverToBoxAdapter(child: Center(child: CircularProgressIndicator())),
      error: (error, stack) => SliverToBoxAdapter(child: Center(child: Text('Error: $error'))),
    );
  }
}
