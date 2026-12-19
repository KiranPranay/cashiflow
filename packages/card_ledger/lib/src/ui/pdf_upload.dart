import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../core/json_util.dart';
import '../data/host_files.dart';
import 'common.dart';
import 'dues.dart';
import 'scope.dart';
import 'statements_screen.dart';
import 'theme.dart';

/// Lets the user pick a statement PDF with the iPhone's own file browser
/// (Files, iCloud Drive, Downloads…), then reads it — asking for its password
/// if it is locked. No extra plugin: a web file input in the WebView the app
/// already ships opens the system document picker. A host that gives
/// [HostFiles.pick] has its own picker used instead (needed on Android).
Future<void> uploadStatementPdf(BuildContext context) async {
  final c = CardLedgerScope.read(context);
  if (c.syncing) {
    toast(context, 'A statement sync is running — try again when it finishes');
    return;
  }
  final pick = c.files.pick;
  if (pick != null) {
    final PickedFile? file;
    try {
      file = await pick('pdf');
    } catch (e) {
      if (context.mounted) toast(context, 'Could not open that file: $e');
      return;
    }
    if (file == null || !context.mounted) return;
    await readPickedStatement(context, file.name, base64Encode(file.bytes));
    return;
  }
  final picked = await showLedgerSheet<({String name, String b64})>(context, (ctx) => const _PdfPickerSheet(), fullHeight: false);
  if (picked == null || !context.mounted) return;
  await readPickedStatement(context, picked.name, picked.b64);
}

/// Reads a picked PDF; prompts for the password while it stays locked.
Future<void> readPickedStatement(BuildContext context, String name, String b64) async {
  final c = CardLedgerScope.read(context);
  final messenger = ScaffoldMessenger.maybeOf(context);
  String? password;
  while (true) {
    final r = await c.uploadStatement(b64: b64, fileName: name, password: password);
    if (!context.mounted) return;
    if (!r.needPassword) {
      final due = r.gid.isEmpty ? null : c.state.dues.where((d) => d.gid == r.gid).firstOrNull;
      messenger?.hideCurrentSnackBar();
      messenger?.showSnackBar(
        SnackBar(
          content: Text(r.cardId.isEmpty ? '✕ ${r.message}' : '✓ ${r.message}'),
          duration: const Duration(seconds: 8),
          action: due == null ? null : SnackBarAction(label: 'View', onPressed: () => openStatement(context, due)),
        ),
      );
      return;
    }
    password = await _askPassword(context, name, wrong: password != null);
    if (password == null) {
      if (context.mounted) toast(context, 'Not read — the PDF is locked');
      return;
    }
  }
}

Future<String?> _askPassword(BuildContext context, String name, {required bool wrong}) {
  final ctl = TextEditingController();
  var show = false;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) => AlertDialog(
        title: const Text('This PDF is locked'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(wrong ? 'That password did not open $name. Try again.' : 'None of the saved bank passwords opens $name.'),
            const SizedBox(height: 12),
            TextField(
              controller: ctl,
              autofocus: true,
              obscureText: !show,
              autocorrect: false,
              enableSuggestions: false,
              onSubmitted: (v) => Navigator.pop(ctx, v),
              decoration: InputDecoration(
                labelText: 'PDF password',
                suffixIcon: IconButton(
                  tooltip: show ? 'Hide' : 'Show',
                  icon: Icon(show ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => set(() => show = !show),
                ),
              ),
            ),
            const SizedBox(height: 8),
            const Hint('Banks print the formula in the statement email. Once it opens, the password is saved for that bank on this phone.'),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(onPressed: () => Navigator.pop(ctx, ctl.text), child: const Text('Open')),
        ],
      ),
    ),
  );
}

class _PdfPickerSheet extends StatefulWidget {
  const _PdfPickerSheet();
  @override
  State<_PdfPickerSheet> createState() => _PdfPickerSheetState();
}

class _PdfPickerSheetState extends State<_PdfPickerSheet> {
  WebViewController? web;
  String status = '';
  bool error = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (web != null) return;
    final cs = Theme.of(context).colorScheme;
    String hex(Color c) => '#${(c.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0')}';
    web = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setBackgroundColor(Colors.transparent)
      ..addJavaScriptChannel('CardLedgerPicker', onMessageReceived: (m) => _onMessage(m.message))
      ..loadHtmlString(_pickerHtml(hex(cs.primary), hex(cs.onPrimary)));
  }

  void _onMessage(String raw) {
    JsonMap msg;
    try {
      msg = asMap(jsonDecode(raw));
    } catch (_) {
      return;
    }
    if (!mounted) return;
    if (msg['reading'] != null) {
      setState(() {
        status = 'Reading ${msg['reading']}…';
        error = false;
      });
    } else if (msg['error'] != null) {
      setState(() {
        status = 'Could not open that file: ${msg['error']}';
        error = true;
      });
    } else if (msg['b64'] is String) {
      Navigator.pop(context, (name: asStr(msg['name']) ?? 'statement.pdf', b64: msg['b64'] as String));
    }
  }

  @override
  Widget build(BuildContext context) {
    final pal = LedgerPalette.of(context);
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Upload a statement PDF', style: Theme.of(context).textTheme.titleLarge?.copyWith(fontWeight: FontWeight.w700)),
            const SizedBox(height: 6),
            const Hint(
              'For a statement that is not in Gmail — e.g. one downloaded from the card’s app. '
              'Its card is found from the card number in the PDF; a new card is added the first time.',
            ),
            const SizedBox(height: 16),
            SizedBox(height: 54, child: web == null ? const SizedBox.shrink() : WebViewWidget(controller: web!)),
            if (status.isNotEmpty) ...[
              const SizedBox(height: 10),
              Row(
                children: [
                  if (!error) const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2)),
                  if (!error) const SizedBox(width: 10),
                  Expanded(
                    child: Text(status, style: TextStyle(color: error ? pal.badInk : pal.muted)),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 8),
            TextButton.icon(
              onPressed: () {
                Navigator.pop(context);
                pushLedgerPage(context, const StatementPdfFilesPage());
              },
              icon: const Icon(Icons.folder_outlined),
              label: const Text('Or pick from the app’s own folder'),
            ),
          ],
        ),
      ),
    );
  }
}

/// The file input fills the button, so the tap lands on it directly (a hidden
/// input behind a label is not reliable in WebKit).
String _pickerHtml(String bg, String fg) =>
    '''<!DOCTYPE html>
<html><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1,maximum-scale=1,user-scalable=no">
<style>
html,body{margin:0;height:100%;background:transparent;-webkit-user-select:none;-webkit-tap-highlight-color:transparent}
.b{position:relative;box-sizing:border-box;height:100%;border-radius:14px;background:$bg;color:$fg;display:flex;align-items:center;justify-content:center;gap:10px;font:600 17px -apple-system,system-ui,sans-serif}
input{position:absolute;inset:0;width:100%;height:100%;opacity:0;cursor:pointer}
</style></head>
<body><div class="b"><span>📄</span><span>Choose a statement PDF</span><input id="f" type="file" accept="application/pdf,.pdf"></div>
<script>
const f = document.getElementById('f');
const say = o => CardLedgerPicker.postMessage(JSON.stringify(o));
f.addEventListener('change', () => {
  const file = f.files && f.files[0];
  if (!file) return;
  say({ reading: file.name });
  const r = new FileReader();
  r.onload = () => { const s = String(r.result); say({ name: file.name, b64: s.slice(s.indexOf(',') + 1) }); f.value = ''; };
  r.onerror = () => say({ error: String((r.error && r.error.message) || r.error) });
  r.readAsDataURL(file);
});
</script></body></html>''';
