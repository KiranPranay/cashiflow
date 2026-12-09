/// A hash that means the same thing on every run.
library;

/// FNV-1a over [input]'s UTF-16 code units, as hex.
///
/// Written out rather than using `String.hashCode` on purpose: Dart makes no
/// promise that `hashCode` is stable between runs or releases, and this value
/// is written to disk and compared against on a later launch. A hash that
/// quietly changes meaning across an app update would make every cached result
/// look stale, which is the one failure this exists to prevent.
String stableDigest(String input) {
  // 64-bit FNV-1a. Multiplication overflows and wraps, which is part of the
  // algorithm rather than a bug.
  var hash = 0xcbf29ce484222325;
  for (final unit in input.codeUnits) {
    hash ^= unit;
    hash *= 0x100000001b3;
  }
  return (hash & 0x7FFFFFFFFFFFFFFF).toRadixString(16);
}
