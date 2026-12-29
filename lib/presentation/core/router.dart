import 'package:cashi_flow/presentation/analytics/analytics_screen.dart';
import 'package:cashi_flow/presentation/dashboard/dashboard_screen.dart';
import 'package:cashi_flow/presentation/transactions/transactions_screen.dart';

import 'package:flutter/material.dart';
import 'package:go_router/go_router.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cashi_flow/presentation/accounts/account_ledger_screen.dart';
import 'package:cashi_flow/presentation/cards/cards_screen.dart';
import 'package:cashi_flow/presentation/onboarding/onboarding_screen.dart';
import 'package:cashi_flow/presentation/inbox/inbox_screen.dart';
import 'package:cashi_flow/presentation/liabilities/liabilities_screen.dart';
import 'package:cashi_flow/presentation/manual_entry/add_transaction_screen.dart';
import 'package:cashi_flow/presentation/chat/chat_screen.dart';
import 'package:cashi_flow/presentation/settings/settings_screen.dart';
import 'package:hive/hive.dart';
import 'package:cashi_flow/domain/models/user_settings_model.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>();
final shellNavigatorKey = GlobalKey<NavigatorState>();

final routerProvider = Provider<GoRouter>((ref) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: '/',
    redirect: (context, state) {
      final box = Hive.box<UserSettingsModel>('user_settings');
      final settings = box.get('settings');
      final isCompleted = settings?.onboardingCompleted ?? false;
      
      final goingToOnboarding = state.matchedLocation == '/onboarding';
      
      if (!isCompleted && !goingToOnboarding) {
        return '/onboarding';
      } else if (isCompleted && goingToOnboarding) {
        return '/';
      }
      return null;
    },
    routes: [
      ShellRoute(
        navigatorKey: shellNavigatorKey,
        builder: (context, state, child) => AppScaffold(child: child),
        routes: [
          GoRoute(
            path: '/',
            builder: (context, state) => const DashboardScreen(),
          ),
          GoRoute(
            path: '/analytics',
            builder: (context, state) => const AnalyticsScreen(),
          ),
          GoRoute(
            path: '/transactions',
            builder: (context, state) => const TransactionsScreen(),
          ),
        ],
      ),

      GoRoute(
        path: '/onboarding',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/inbox',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const InboxScreen(),
      ),
      GoRoute(
        path: '/add_transaction',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const AddTransactionScreen(),
      ),
      GoRoute(
        path: '/liabilities',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const LiabilitiesScreen(),
      ),
      GoRoute(
        path: '/cards',
        parentNavigatorKey: rootNavigatorKey,
        // '/cards?tab=settings' opens on one of its tabs.
        builder: (context, state) => CardsScreen(
          tab: CardsTab.values.asNameMap()[state.uri.queryParameters['tab']] ??
              CardsTab.overview,
        ),
      ),
      GoRoute(
        path: '/ask',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const ChatScreen(),
      ),
      GoRoute(
        path: '/settings',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/account/:id',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) =>
            AccountLedgerScreen(accountId: state.pathParameters['id']!),
      ),
    ],
  );
});

class AppScaffold extends StatelessWidget {
  final Widget child;
  const AppScaffold({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    // Current route to manage navigation bar state
    final GoRouterState state = GoRouterState.of(context);
    final String location = state.uri.toString();
    
    int currentIndex = 0;
    if (location == '/') currentIndex = 0;
    if (location == '/transactions') currentIndex = 1;
    if (location == '/analytics') currentIndex = 2;
    if (location == '/settings') currentIndex = 3;

    return Scaffold(
      body: child,
      extendBody: true, // required for notched bottom app bar transparency
      floatingActionButtonLocation: FloatingActionButtonLocation.centerDocked,
      floatingActionButton: FloatingActionButton(
        onPressed: () => context.push('/add_transaction'),
        child: const Icon(Icons.add, size: 28),
      ),
      bottomNavigationBar: BottomAppBar(
        shape: const CircularNotchedRectangle(),
        notchMargin: 8.0,
        clipBehavior: Clip.antiAlias,
        height: 70,
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceAround,
          children: [
            _NavBarIcon(
              icon: Icons.home_rounded,
              isSelected: currentIndex == 0,
              onTap: () => context.go('/'),
            ),
            _NavBarIcon(
              icon: Icons.receipt_long_rounded,
              isSelected: currentIndex == 1,
              onTap: () => context.go('/transactions'),
            ),
            const SizedBox(width: 48), // Space for the notched FAB
            _NavBarIcon(
              icon: Icons.account_balance_wallet_rounded,
              isSelected: currentIndex == 2,
              onTap: () => context.go('/analytics'),
            ),
            _NavBarIcon(
              icon: Icons.person_outline_rounded,
              isSelected: currentIndex == 3,
              onTap: () => context.push('/settings'),
            ),
          ],
        ),
      ),
    );
  }
}

class _NavBarIcon extends StatelessWidget {
  final IconData icon;
  final bool isSelected;
  final VoidCallback onTap;

  const _NavBarIcon({
    required this.icon,
    required this.isSelected,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final color = isSelected
        ? Theme.of(context).colorScheme.primary
        : Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.4);
        
    return IconButton(
      icon: Icon(icon, size: 28),
      color: color,
      onPressed: onTap,
    );
  }
}
