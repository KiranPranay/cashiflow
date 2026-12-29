/// Which other apps on this phone may read the figures.
///
/// Everything here starts shut. An app that asks is turned away and recorded,
/// and nothing it asked for is served until this page says so. Taking it back
/// is one tap, and takes effect on the next read rather than at some later
/// sync, because there is nothing held anywhere else.
library;

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../data/services/ai_export_service.dart';
import '../../data/services/ai_gateway_service.dart';
import '../../domain/ai_access.dart';
import '../../domain/ai_mcp.dart';

/// The query titles, as the tool list already words them.
Map<String, String> _toolTitles() =>
    {for (final tool in mcpTools()) tool.name: tool.title};

class AppAccessScreen extends ConsumerStatefulWidget {
  const AppAccessScreen({super.key});

  @override
  ConsumerState<AppAccessScreen> createState() => _AppAccessScreenState();
}

class _AppAccessScreenState extends ConsumerState<AppAccessScreen> {
  List<AppGrant> _grants = const [];
  List<AccessRequest> _requests = const [];
  GatewayFreshness _freshness = const GatewayFreshness();
  bool _shareNames = false;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    _reload();
  }

  Future<void> _reload() async {
    final service = ref.read(aiGatewayServiceProvider);
    try {
      final grants = await service.grants();
      final requests = await service.requests();
      final freshness = await service.freshness();
      final shareNames = await service.shareHolderNames();
      if (!mounted) return;
      setState(() {
        _grants = grants;
        _requests = requests;
        _freshness = freshness;
        _shareNames = shareNames;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() => _loading = false);
      _say('Could not read who has access: $error');
    }
  }

  void _say(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _refreshFigures() async {
    final snapshot = ref.read(financialSnapshotProvider);
    try {
      final written =
          await ref.read(gatewayPublisherProvider).publishNow(snapshot);
      if (!mounted) return;
      setState(() => _freshness = written);
      _say('Figures written. Anything reading them now sees today.');
    } catch (error) {
      _say('Could not write the figures: $error');
    }
  }

  Future<void> _decide(
    String package,
    String label,
    AccessState state, {
    Set<String> tools = const <String>{},
  }) async {
    await ref.read(aiGatewayServiceProvider).decide(
          package: package,
          label: label,
          state: state,
          tools: tools,
        );
    await _reload();
  }

  Future<void> _askWhatToAllow(String package, String label,
      {Set<String> already = const <String>{}}) async {
    final chosen = await showDialog<Set<String>>(
      context: context,
      builder: (context) => _ToolPicker(
        label: label,
        package: package,
        initial: already.isEmpty ? kGrantableTools.toSet() : already,
      ),
    );
    if (chosen == null) return;
    if (chosen.isEmpty) {
      // An allowed app with nothing to read is a confusing state to leave
      // behind. Say what it means and write the simpler thing.
      await _decide(package, label, AccessState.denied);
      _say('$label can read nothing. That is the same as refusing it.');
      return;
    }
    await _decide(package, label, AccessState.allowed, tools: chosen);
    _say('$label can read ${chosen.length} of ${kGrantableTools.length}.');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final allowed = _grants.where((g) => g.state == AccessState.allowed).toList();
    final denied = _grants.where((g) => g.state == AccessState.denied).toList();

    return Scaffold(
      appBar: AppBar(
        title: const Text('App access'),
        actions: [
          IconButton(
            tooltip: 'Check again',
            onPressed: _reload,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : RefreshIndicator(
              onRefresh: _reload,
              child: ListView(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 48),
                children: [
                  _explainer(theme),
                  const SizedBox(height: 16),
                  _freshnessCard(theme),
                  if (_requests.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    _header(theme, 'ASKING NOW', _requests.length),
                    for (final request in _requests) _requestTile(theme, request),
                  ],
                  const SizedBox(height: 24),
                  _header(theme, 'ALLOWED', allowed.length),
                  if (allowed.isEmpty)
                    _empty(theme, 'Nothing on this phone can read your figures.'),
                  for (final grant in allowed) _grantTile(theme, grant),
                  if (denied.isNotEmpty) ...[
                    const SizedBox(height: 24),
                    _header(theme, 'REFUSED', denied.length),
                    for (final grant in denied) _deniedTile(theme, grant),
                  ],
                  const SizedBox(height: 24),
                  _header(theme, 'OTHER PEOPLE', null),
                  Card(
                    margin: EdgeInsets.zero,
                    child: SwitchListTile(
                      value: _shareNames,
                      title: const Text('Name whose card it is'),
                      subtitle: const Text(
                          'Off: a borrowed card reads as "someone else". '
                          'What is owed is reported either way'),
                      onChanged: (value) async {
                        await ref
                            .read(aiGatewayServiceProvider)
                            .setShareHolderNames(value);
                        setState(() => _shareNames = value);
                        await _refreshFigures();
                      },
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    'This covers the holder field only. Anything you typed '
                    'yourself goes out as you wrote it — a card named '
                    '"Nithin Cycle", a loan named "Repaid Sriram", a payment '
                    'titled "To Nithin". Rewriting those would also rename '
                    '"Kotak Mahindra Bank", so the app leaves your own words '
                    'alone. Rename the account or the loan if you would rather '
                    'a name did not go out.',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: theme.colorScheme.outline),
                  ),
                ],
              ),
            ),
    );
  }

  Widget _explainer(ThemeData theme) => Card(
        margin: EdgeInsets.zero,
        color: theme.colorScheme.surfaceContainerHighest,
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(children: [
                Icon(Icons.phonelink_lock_outlined,
                    color: theme.colorScheme.primary),
                const SizedBox(width: 10),
                Expanded(
                  child: Text('A door between apps on this phone',
                      style: theme.textTheme.titleMedium
                          ?.copyWith(fontWeight: FontWeight.w600)),
                ),
              ]),
              const SizedBox(height: 10),
              Text(
                'Another app on this phone can ask Cashi Flow for your '
                'balances, card dues, upcoming instalments and recent '
                'transactions. It gets nothing until you allow it here, and '
                'nothing at all can be written back.\n\n'
                'This is not the internet. Cashi Flow holds no permission to '
                'reach the network, and this did not add one.',
                style: theme.textTheme.bodyMedium,
              ),
            ],
          ),
        ),
      );

  Widget _freshnessCard(ThemeData theme) {
    final age = _freshness.age;
    final stale = age != null && age > const Duration(days: 2);
    return Card(
      margin: EdgeInsets.zero,
      child: ListTile(
        leading: Icon(
          _freshness.exists
              ? (stale ? Icons.schedule : Icons.check_circle_outline)
              : Icons.error_outline,
          color: _freshness.exists
              ? (stale ? theme.colorScheme.tertiary : theme.colorScheme.primary)
              : theme.colorScheme.error,
        ),
        title: Text(_freshness.exists
            ? 'Figures written ${_ago(age!)}'
            : 'No figures written yet'),
        subtitle: Text(_freshness.exists
            ? 'An app reading them is told this age, so it cannot mistake '
                'them for live'
            : 'Nothing can be read until these are written'),
        trailing: TextButton(
          onPressed: _refreshFigures,
          child: const Text('Write now'),
        ),
      ),
    );
  }

  Widget _header(ThemeData theme, String text, int? count) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 8),
        child: Text(
          count == null ? text : '$text · $count',
          style: theme.textTheme.labelMedium?.copyWith(
            color: theme.colorScheme.outline,
            letterSpacing: 1.1,
            fontWeight: FontWeight.w700,
          ),
        ),
      );

  Widget _empty(ThemeData theme, String text) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 4, 4),
        child: Text(text,
            style: theme.textTheme.bodyMedium
                ?.copyWith(color: theme.colorScheme.outline)),
      );

  Widget _requestTile(ThemeData theme, AccessRequest request) {
    final titles = _toolTitles();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(request.label,
                style: theme.textTheme.titleMedium
                    ?.copyWith(fontWeight: FontWeight.w600)),
            Text(request.package,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline)),
            const SizedBox(height: 6),
            Text(
              'Wanted: ${titles[request.tool] ?? request.tool}'
              '${request.attempts > 1 ? ' · asked ${request.attempts} times' : ''}'
              ' · ${_ago(DateTime.now().difference(request.askedAt))}',
              style: theme.textTheme.bodySmall,
            ),
            const SizedBox(height: 4),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => _decide(
                      request.package, request.label, AccessState.denied),
                  child: const Text('Refuse'),
                ),
                const SizedBox(width: 4),
                FilledButton(
                  onPressed: () =>
                      _askWhatToAllow(request.package, request.label),
                  child: const Text('Allow…'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _grantTile(ThemeData theme, AppGrant grant) {
    final titles = _toolTitles();
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      child: ExpansionTile(
        shape: const Border(),
        leading: Icon(Icons.verified_user_outlined,
            color: theme.colorScheme.primary),
        title: Text(grant.label,
            style: const TextStyle(fontWeight: FontWeight.w600)),
        subtitle: Text(
          '${grant.tools.length} of ${kGrantableTools.length}'
          '${grant.reads == 0 ? ' · never read' : ' · read ${grant.reads} times'}'
          '${grant.lastReadAt == null ? '' : ', last ${_ago(DateTime.now().difference(grant.lastReadAt!))}'}',
        ),
        childrenPadding: const EdgeInsets.fromLTRB(16, 0, 8, 8),
        children: [
          Align(
            alignment: Alignment.centerLeft,
            child: Text(grant.package,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.outline)),
          ),
          const SizedBox(height: 8),
          for (final tool in sortedTools(grant.tools))
            Align(
              alignment: Alignment.centerLeft,
              child: Text('· ${titles[tool] ?? tool}',
                  style: theme.textTheme.bodyMedium),
            ),
          const SizedBox(height: 4),
          Row(
            mainAxisAlignment: MainAxisAlignment.end,
            children: [
              TextButton(
                onPressed: () => _askWhatToAllow(grant.package, grant.label,
                    already: grant.tools),
                child: const Text('Change'),
              ),
              const SizedBox(width: 4),
              TextButton(
                style: TextButton.styleFrom(
                    foregroundColor: theme.colorScheme.error),
                onPressed: () async {
                  await _decide(
                      grant.package, grant.label, AccessState.denied);
                  _say('${grant.label} can no longer read anything.');
                },
                child: const Text('Take it back'),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _deniedTile(ThemeData theme, AppGrant grant) => Card(
        margin: const EdgeInsets.only(bottom: 8),
        child: ListTile(
          leading: Icon(Icons.block, color: theme.colorScheme.outline),
          title: Text(grant.label),
          subtitle: Text('${grant.package}\nIt cannot ask again until you '
              'forget it here'),
          isThreeLine: true,
          trailing: TextButton(
            onPressed: () async {
              await ref.read(aiGatewayServiceProvider).forget(grant.package);
              await _reload();
            },
            child: const Text('Forget'),
          ),
        ),
      );

  /// Plain words for an age. Settings is read at a glance, not parsed.
  String _ago(Duration age) {
    if (age.inMinutes < 1) return 'just now';
    if (age.inMinutes < 60) return '${age.inMinutes} min ago';
    if (age.inHours < 24) return '${age.inHours} h ago';
    if (age.inDays == 1) return 'yesterday';
    return '${age.inDays} days ago';
  }
}

/// Which of the five an app may call. Every one is a separate yes.
class _ToolPicker extends StatefulWidget {
  const _ToolPicker({
    required this.label,
    required this.package,
    required this.initial,
  });

  final String label;
  final String package;
  final Set<String> initial;

  @override
  State<_ToolPicker> createState() => _ToolPickerState();
}

class _ToolPickerState extends State<_ToolPicker> {
  late final Set<String> _chosen = {...widget.initial};

  @override
  Widget build(BuildContext context) {
    final tools = mcpTools();
    return AlertDialog(
      title: Text('What may ${widget.label} read?'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.package,
                style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.outline)),
            const SizedBox(height: 8),
            for (final tool in tools)
              CheckboxListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _chosen.contains(tool.name),
                title: Text(tool.title),
                onChanged: (on) => setState(() {
                  if (on ?? false) {
                    _chosen.add(tool.name);
                  } else {
                    _chosen.remove(tool.name);
                  }
                }),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context, _chosen),
          child: const Text('Allow'),
        ),
      ],
    );
  }
}
