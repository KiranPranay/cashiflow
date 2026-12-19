import 'models.dart';

/// A card's product name and its ••last-4, split apart.
class CardIdent {
  const CardIdent(this.name, this.last4, this.full);
  final String name;
  final String last4;
  final String full;
}

final RegExp _last4Re = RegExp(r'[\s·]*[•·]{2}\s*(\d{4})\s*$');

/// "Amazon Pay ICICI ••1234" → name "Amazon Pay ICICI", last4 "1234".
CardIdent cardIdent(LedgerCard? card) {
  final full = card?.name ?? '';
  final m = _last4Re.firstMatch(full);
  if (m == null) return CardIdent(full, '', full);
  final name = full.substring(0, m.start).trim();
  return CardIdent(name.isEmpty ? full : name, m.group(1)!, full);
}

String networkFromName(String? s) {
  final t = s ?? '';
  if (RegExp(r'\brupay\b', caseSensitive: false).hasMatch(t)) return 'rupay';
  if (RegExp(r'\bvisa\b', caseSensitive: false).hasMatch(t)) return 'visa';
  if (RegExp(r'master\s*card', caseSensitive: false).hasMatch(t)) return 'mastercard';
  if (RegExp(r'\bamex\b|american\s+express', caseSensitive: false).hasMatch(t)) return 'amex';
  if (RegExp(r'\bdiners\b', caseSensitive: false).hasMatch(t)) return 'diners';
  return '';
}

/// Network from the leading digits of a card number.
String networkFromBin(String? bin) {
  final b = bin ?? '';
  if (!RegExp(r'^\d{4}').hasMatch(b)) return '';
  final n4 = int.parse(b.substring(0, 4));
  if (b.startsWith('4')) return 'visa';
  if (RegExp(r'^5[1-5]').hasMatch(b) || (n4 >= 2221 && n4 <= 2720)) return 'mastercard';
  if (RegExp(r'^3[47]').hasMatch(b)) return 'amex';
  if (RegExp(r'^(?:36|38|30[0-5]|3095)').hasMatch(b)) return 'diners';
  if (RegExp(r'^(?:60|65|81|82|508|353|356)').hasMatch(b)) return 'rupay';
  return '';
}

/// Where a card's network came from.
enum NetworkSource { none, manual, statement, name }

/// What a card shows: your choice, else its statement's card number, else its name.
({String key, NetworkSource src}) cardNetwork(LedgerCard? c) {
  if (c == null) return (key: '', src: NetworkSource.none);
  if (CardNetwork.isKey(c.network)) return (key: c.network!, src: NetworkSource.manual);
  if (CardNetwork.isKey(c.networkAuto)) return (key: c.networkAuto!, src: NetworkSource.statement);
  final n = networkFromName(c.name);
  return n.isNotEmpty ? (key: n, src: NetworkSource.name) : (key: '', src: NetworkSource.none);
}

/// Whether the card's name already says its bank ("YES BANK Credit Card").
bool bankInName(LedgerCard? c) {
  final w = RegExp(r'[a-z]{2,}').firstMatch((c?.bank ?? '').toLowerCase());
  if (w == null) return false;
  return (c?.name ?? '').toLowerCase().replaceAll(RegExp(r'[^a-z]'), '').contains(w.group(0)!);
}

/// The line under a dues row's card name: its bank, unless the name says it.
String dueBankText(LedgerCard? c) {
  if (c == null || (c.bank ?? '').isEmpty) return 'Issuer not recorded';
  return bankInName(c) ? '' : c.bank!;
}
