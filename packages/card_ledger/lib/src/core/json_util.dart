import 'dart:math';

/// A decoded JSON object.
typedef JsonMap = Map<String, dynamic>;

final Random _rng = Random.secure();

/// A random RFC 4122 v4 id, the same shape the web app's `crypto.randomUUID()`
/// produces, so ids from either side never collide in style or value.
String newId() {
  final b = List<int>.generate(16, (_) => _rng.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  String h(int i) => b[i].toRadixString(16).padLeft(2, '0');
  final s = List.generate(16, h).join();
  return '${s.substring(0, 8)}-${s.substring(8, 12)}-${s.substring(12, 16)}-'
      '${s.substring(16, 20)}-${s.substring(20)}';
}

/// A finite number, or null.
double? asNum(Object? v) {
  if (v is num && v.isFinite) return v.toDouble();
  return null;
}

/// A finite number, or [fallback].
double asNumOr(Object? v, double fallback) => asNum(v) ?? fallback;

int? asInt(Object? v) {
  final n = asNum(v);
  return n?.round();
}

String? asStr(Object? v) => v is String ? v : null;

bool asBool(Object? v) => v == true;

/// Numbers are written the way JavaScript writes them: a whole value as an
/// integer (`212`, not `212.0`), so a backup reads the same in either app.
Object wnum(double v) {
  if (v == v.roundToDouble() && v.abs() < 9e15) return v.toInt();
  return v;
}

bool isObj(Object? v) => v is Map;

JsonMap asMap(Object? v) {
  if (v is Map<String, dynamic>) return v;
  if (v is Map) return v.map((k, val) => MapEntry('$k', val));
  return <String, dynamic>{};
}

/// Copies every key of [src] not in [known] — fields this version does not
/// model are carried through untouched, so a backup written here still has
/// everything the web app put in it.
JsonMap extrasOf(JsonMap src, Set<String> known) {
  final out = <String, dynamic>{};
  src.forEach((k, v) {
    if (!known.contains(k)) out[k] = v;
  });
  return out;
}

final RegExp isoDateRe = RegExp(r'^\d{4}-\d{2}-\d{2}');
final RegExp hexColorRe = RegExp(r'^#[0-9a-fA-F]{3,8}$');

bool isIsoish(Object? v) => v is String && isoDateRe.hasMatch(v);
bool isHexColor(Object? v) => v is String && hexColorRe.hasMatch(v);
