/// Tiny hand-written relative-time formatter (avoids pulling in intl just for
/// this). Returns strings like "just now", "2 min ago", "3 hrs ago".
String relativeTime(DateTime? time) {
  if (time == null) return 'never';

  final diff = DateTime.now().difference(time);

  // Future or sub-minute => treat as "just now".
  if (diff.isNegative || diff.inSeconds < 60) return 'just now';

  if (diff.inMinutes < 60) {
    final m = diff.inMinutes;
    return '$m min ago';
  }
  if (diff.inHours < 24) {
    final h = diff.inHours;
    return '$h hr${h == 1 ? '' : 's'} ago';
  }
  if (diff.inDays < 7) {
    final d = diff.inDays;
    return '$d day${d == 1 ? '' : 's'} ago';
  }

  // Older than a week: fall back to a short date.
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(time.day)}/${two(time.month)}/${time.year}';
}
