/// Turning what the model emits into what a person should read.
///
/// Qwen 3.5 is a reasoning model: it writes its working inside `<think>` tags
/// before answering. On the first real reply on the phone that working went
/// straight into the bubble, so the answer began with those tags before "You are owed
/// ...". It also writes Markdown, which a plain text widget shows as asterisks.
///
/// Both are presentation, not content, and both are stripped here rather than
/// asked away in the prompt — an instruction is a request, and this has to
/// hold every time.
library;

/// Everything the model has said that is meant for the reader.
///
/// While a `<think>` block is still open the working has not finished, so
/// there is nothing to show yet and this returns what came before it. That is
/// usually empty, which is correct: the screen says it is thinking.
String visibleAnswer(String raw) {
  var text = raw;

  // Closed blocks, however many, including the newlines they sit between.
  text = text.replaceAll(
    RegExp(r'<think>[\s\S]*?</think>', caseSensitive: false),
    '',
  );

  // A block that has been opened and not yet closed: everything from it on is
  // working in progress, not an answer.
  final opened = text.toLowerCase().indexOf('<think>');
  if (opened >= 0) text = text.substring(0, opened);

  // A stray closing tag, which happens when a model is prompted mid-thought.
  text = text.replaceAll(RegExp(r'</?think>', caseSensitive: false), '');

  return stripMarkdown(text).trim();
}

/// Markdown emphasis and headings, removed rather than rendered.
///
/// Rendering it would mean a Markdown widget and a dependency, for text that
/// is three sentences long. The asterisks are the problem, not the lack of
/// bold.
String stripMarkdown(String text) {
  var out = text;
  // Bold and italic, innermost first so ***both*** comes out clean.
  out = out.replaceAllMapped(
      RegExp(r'\*\*\*(.+?)\*\*\*', dotAll: true), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'\*\*(.+?)\*\*', dotAll: true), (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'(?<!\*)\*(?!\s)(.+?)(?<!\s)\*(?!\*)', dotAll: true),
      (m) => m.group(1)!);
  out = out.replaceAllMapped(
      RegExp(r'__(.+?)__', dotAll: true), (m) => m.group(1)!);
  // Headings, and the bullet markers Markdown uses that a list does not need.
  out = out.replaceAll(RegExp(r'^#{1,6}\s*', multiLine: true), '');
  out = out.replaceAll(RegExp(r'^\s*[-*]\s+', multiLine: true), '• ');
  // Three or more blank lines, which reasoning models like to leave behind.
  out = out.replaceAll(RegExp(r'\n{3,}'), '\n\n');
  return out;
}
