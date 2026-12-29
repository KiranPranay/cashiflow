/// Remembering what was said earlier in a conversation.
///
/// A chat outgrows the model's context window long before it outgrows the
/// user's memory of it. Qwen 3.5 on a Pixel 9a reports a context of a few
/// thousand tokens, which is perhaps thirty exchanges — and the question
/// "what was that figure you gave me for November?" can easily land on turn
/// two hundred. Sending the whole transcript is not an option, and sending
/// only the last few turns means the assistant forgets everything else.
///
/// So older turns are kept out of the prompt and fetched back only when they
/// look relevant to what was just asked. That needs a way to compare a new
/// question against every stored turn, cheaply, on a phone, with no network.
///
/// ## What the vectors are, and what they are not
///
/// Tara Core exposes generation, not embeddings — there is no `embed` call in
/// its SDK, and no second model worth shipping just for this. So the vectors
/// here are computed arithmetically from the text itself: words and character
/// triples, hashed into a fixed number of buckets and weighted by how often
/// they occur.
///
/// That makes this a lexical index, not a semantic one. It will connect
/// "spent on groceries" to "grocery spending" because they share words and
/// word fragments. It will *not* connect "how much did I burn through on
/// food" to "grocery spending", because those have almost no surface overlap.
/// A sentence-embedding model would; this does not, and no amount of tuning
/// here will make it. It is chosen because it is honest about its cost: no
/// model to load, no second engine, no cold start, and a search over ten
/// thousand turns that finishes in milliseconds.
///
/// If an embedding model ever becomes available on the device, [embed] is the
/// only function that has to change — everything downstream of it works on
/// whatever vectors it is handed.
library;

import 'dart:math' as math;

/// How many buckets a message is hashed into.
///
/// 256 doubles is about two kilobytes per stored message, so ten thousand
/// turns cost twenty megabytes — more than the ledger, and worth knowing
/// about, but not enough to matter against the phone's storage. Fewer buckets
/// would collide more: a short message touches perhaps forty features, and at
/// 64 buckets most of them would land on top of each other and the comparison
/// would be noise.
const int kEmbeddingDimensions = 256;

/// Words carried by almost every sentence, which therefore say nothing about
/// which sentence this is.
///
/// Without this list a question beginning "what is the ..." matches every
/// other question beginning "what is the ...", and the retrieved turns are
/// whichever ones happened to be phrased most politely.
const Set<String> kChatStopWords = {
  'a', 'an', 'and', 'any', 'are', 'as', 'at', 'be', 'been', 'but', 'by',
  'can', 'did', 'do', 'does', 'for', 'from', 'had', 'has', 'have', 'how',
  'i', 'if', 'in', 'is', 'it', 'its', 'me', 'my', 'of', 'on', 'or', 'our',
  'so', 'than', 'that', 'the', 'their', 'them', 'then', 'there', 'these',
  'they', 'this', 'to', 'was', 'were', 'what', 'when', 'where', 'which',
  'who', 'why', 'will', 'with', 'would', 'you', 'your',
};

/// Length of the character runs taken from each word.
///
/// Three is short enough that "spend", "spent" and "spending" share most of
/// their triples, and long enough that unrelated words mostly do not.
const int kCharGram = 3;

/// Splits text into the features that get hashed: the words themselves, and
/// the character triples inside each word.
///
/// Exposed because a retrieval that surprises somebody is almost always a
/// disagreement about what counted as a word.
List<String> featuresOf(String text) {
  final words = text
      .toLowerCase()
      .split(RegExp(r'[^a-z0-9₹]+'))
      .where((w) => w.isNotEmpty)
      .where((w) => !kChatStopWords.contains(w))
      .toList();
  final features = <String>[];
  for (final word in words) {
    features.add('w:$word');
    // Padded, so a short word still yields the triples that span its edges
    // and "cab" can match "cabs" on more than one feature.
    final padded = ' $word ';
    for (var i = 0; i + kCharGram <= padded.length; i++) {
      features.add('c:${padded.substring(i, i + kCharGram)}');
    }
  }
  return features;
}

/// FNV-1a, 32-bit. Stable across runs and platforms, which Dart's own
/// [Object.hashCode] is explicitly not — a stored vector has to still mean the
/// same thing after the app restarts.
int stableHash(String s) {
  var hash = 0x811c9dc5;
  for (var i = 0; i < s.length; i++) {
    hash ^= s.codeUnitAt(i) & 0xff;
    hash = (hash * 0x01000193) & 0xffffffff;
  }
  return hash;
}

/// Turns text into a unit-length vector.
///
/// Term frequency is dampened with a logarithm: a message that says "card"
/// eight times is about cards, but not eight times as much about cards as one
/// that says it once, and without the damping long messages drown short ones.
///
/// Each feature also contributes a sign drawn from its own hash. Two different
/// features landing in the same bucket then cancel as often as they reinforce,
/// instead of always inflating it.
List<double> embed(String text) {
  final vector = List<double>.filled(kEmbeddingDimensions, 0);
  final counts = <String, int>{};
  for (final feature in featuresOf(text)) {
    counts[feature] = (counts[feature] ?? 0) + 1;
  }
  for (final entry in counts.entries) {
    final hash = stableHash(entry.key);
    final bucket = hash % kEmbeddingDimensions;
    final sign = (hash >> 31) & 1 == 1 ? -1.0 : 1.0;
    vector[bucket] += sign * (1 + math.log(entry.value));
  }
  return normalise(vector);
}

/// Scales a vector to unit length, so that comparing two of them is a dot
/// product and nothing longer. An all-zero vector — text with no features
/// left after stop words — is returned unchanged rather than divided by zero.
List<double> normalise(List<double> vector) {
  var sum = 0.0;
  for (final v in vector) {
    sum += v * v;
  }
  if (sum == 0) return vector;
  final length = math.sqrt(sum);
  return [for (final v in vector) v / length];
}

/// Closeness of two unit vectors, from -1 to 1.
///
/// Returns 0 for vectors of different lengths rather than throwing: a stored
/// vector from an older build is a reason to ignore that turn, not to break
/// the conversation.
double similarity(List<double> a, List<double> b) {
  if (a.length != b.length) return 0;
  var dot = 0.0;
  for (var i = 0; i < a.length; i++) {
    dot += a[i] * b[i];
  }
  return dot;
}

/// Anything with a vector that can be looked up and shown.
abstract class Recallable {
  List<double> get vector;
  DateTime get at;
}

/// One stored turn and how closely it matched.
class Recalled<T extends Recallable> {
  final T item;
  final double score;

  const Recalled(this.item, this.score);
}

/// Below this, a match is coincidence.
///
/// Two unrelated sentences still share a few character triples, which puts a
/// floor of roughly 0.1 on everything. Retrieving at that level fills the
/// prompt with turns that have nothing to do with the question, and the model
/// answers the wrong one of them.
const double kRecallFloor = 0.22;

/// The stored turns most like [query], strongest first.
///
/// Scans everything. That is deliberate: ten thousand dot products over 256
/// doubles is a few million multiplications, which is milliseconds, and an
/// index that has to be kept in step with the box is a second place for the
/// truth to live.
List<Recalled<T>> recall<T extends Recallable>(
  List<double> query,
  Iterable<T> from, {
  int limit = 6,
  double floor = kRecallFloor,
  bool Function(T)? where,
}) {
  final scored = <Recalled<T>>[];
  for (final item in from) {
    if (where != null && !where(item)) continue;
    final score = similarity(query, item.vector);
    if (score < floor) continue;
    scored.add(Recalled(item, score));
  }
  scored.sort((a, b) {
    final byScore = b.score.compareTo(a.score);
    // Same score, newer first: if two turns are equally relevant the later one
    // is likelier to be the one being referred to.
    return byScore != 0 ? byScore : b.item.at.compareTo(a.item.at);
  });
  return scored.take(limit).toList();
}
