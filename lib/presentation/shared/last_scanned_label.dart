import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:cashi_flow/core/relative_time.dart';
import 'package:cashi_flow/domain/providers/last_scan_provider.dart';
import 'package:cashi_flow/data/services/notification_service.dart';

/// Subtle "Last scanned: `relative time`" indicator. When [showSyncAction] is
/// true it is tappable to manually trigger a sync. Uses theme colors.
class LastScannedLabel extends ConsumerWidget {
  final bool showSyncAction;
  const LastScannedLabel({super.key, this.showSyncAction = true});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Rebuild periodically so the relative time stays fresh.
    ref.watch(clockTickProvider);
    final lastScan = ref.watch(lastScanProvider);
    final scheme = Theme.of(context).colorScheme;

    final content = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Icon(Icons.sync_rounded, size: 14, color: scheme.onSurfaceVariant),
        const SizedBox(width: 6),
        Text(
          'Last scanned: ${relativeTime(lastScan)}',
          style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
        ),
      ],
    );

    if (!showSyncAction) return content;

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => ref.read(notificationServiceProvider).syncOfflineQueue(),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 4),
        child: content,
      ),
    );
  }
}
