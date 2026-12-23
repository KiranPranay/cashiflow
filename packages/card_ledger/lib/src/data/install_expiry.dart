import 'dart:convert';
import 'dart:io';

/// When this installed copy of the app stops opening, or null when it doesn't
/// (an App Store or TestFlight copy, or a platform other than iOS).
///
/// An app signed with a personal Apple ID runs for 7 days (a paid developer
/// account: a year). The date is in `embedded.mobileprovision`, the signing
/// profile iOS keeps inside the installed app, next to its executable. Reading
/// it there means it always belongs to the copy that is running, and that
/// reinstalling the app moves it on.
Future<DateTime?> readInstallExpiry({String? executable}) async {
  if (executable == null && !Platform.isIOS) return null;
  try {
    final app = File(executable ?? Platform.resolvedExecutable).parent;
    final profile = File('${app.path}${Platform.pathSeparator}embedded.mobileprovision');
    if (!await profile.exists()) return null;
    return provisionExpiry(await profile.readAsBytes());
  } catch (_) {
    // not knowing the date only means it is not shown
    return null;
  }
}

/// The expiry date in a signing profile: a property list inside a signed
/// (binary) envelope, so it is searched for rather than parsed.
DateTime? provisionExpiry(List<int> bytes) {
  final m = RegExp(r'<key>ExpirationDate</key>\s*<date>([^<]+)</date>').firstMatch(latin1.decode(bytes));
  return m == null ? null : DateTime.tryParse(m.group(1)!.trim());
}
