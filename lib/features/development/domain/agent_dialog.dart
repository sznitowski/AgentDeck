/// One choice of a question the agent shows in its terminal.
class AgentDialogOption {
  const AgentDialogOption(this.label, {this.number});
  final String label;

  /// Number the agent shows before the choice, if any.
  final int? number;
}

/// A confirmation or choice the agent shows in its terminal, such as Claude
/// Code's "Do you want to proceed?" or "Trust this folder?", read from the
/// screen so the owner can answer it with a tap.
class AgentDialog {
  const AgentDialog({
    required this.question,
    required this.options,
    required this.selected,
    this.context = '',
    this.hint,
  });

  final String question;
  final List<AgentDialogOption> options;

  /// Index of the option the selection cursor is on.
  final int selected;

  /// Lines above the question, such as the command to approve.
  final String context;

  /// Key hint under the options, such as "enter to confirm · esc to cancel".
  final String? hint;

  /// Identifies the question and its choices, to check that the agent still
  /// shows the same question before an answer is confirmed.
  String get signature =>
      [question, for (final option in options) option.label].join('\n');

  /// Whether option [index] grants permission beyond this one request, as
  /// "Yes, and don't ask again…" does; the app confirms those separately.
  bool widensPermissions(int index) => _widening.hasMatch(options[index].label);
}

final _widening = RegExp(
    r"don.?t ask again|always allow|allow all|for (the rest of )?this session|"
    r'auto-accept|bypass',
    caseSensitive: false);

/// A selection cursor before a choice: "❯ 1. Yes" (Claude Code),
/// "› 1. Yes, proceed" (Codex) or "❯ No, exit".
final _cursorLine = RegExp(r'^(\s*)([❯›])(\s+)(\S.*)$');

/// The prompt line of an input box, even when empty.
final _promptLine = RegExp(r'^\s*[❯›](\s|$)');
final _numbered = RegExp(r'^(\d{1,2})[.)]\s+(.*)$');
final _rule = RegExp(r'^\s*[╭╰]?[─━═]{6,}[╮╯]?\s*$');
final _footer = RegExp(
    r'enter to (confirm|select|submit|continue)|esc to (cancel|exit|go back)|'
    r'↑\s*/\s*↓|tab to amend',
    caseSensitive: false);

/// Reads the question the agent shows at the bottom of [screen], or null
/// when it shows none. A question has at least two choices under a
/// selection cursor that are numbered 1, 2, … or followed by a key hint, as
/// in Claude Code's dialogs; the prompt box, which sits between two rules,
/// and earlier prompts in the scrollback are not questions.
AgentDialog? parseAgentDialog(String screen) {
  final all = screen.replaceAll('\r', '').split('\n').map(_unbox).toList();
  while (all.isNotEmpty && all.last.trim().isEmpty) {
    all.removeLast();
  }
  final lines = all.length > 40 ? all.sublist(all.length - 40) : all;

  // The last line with a selection cursor, near the bottom.
  var cursor = -1;
  for (var i = lines.length - 1; i >= 0 && i >= lines.length - 25; i--) {
    if (_cursorLine.hasMatch(lines[i])) {
      cursor = i;
      break;
    }
  }
  if (cursor < 0) return null;
  final column = _textColumn(lines[cursor]);

  bool inBlock(int i) {
    final line = lines[i];
    if (line.trim().isEmpty || _rule.hasMatch(line)) return false;
    if (_cursorLine.hasMatch(line)) return _textColumn(line) == column;
    return _indent(line) >= column;
  }

  var start = cursor;
  while (start > 0 && inBlock(start - 1)) {
    start--;
  }
  var end = cursor;
  while (end + 1 < lines.length && inBlock(end + 1)) {
    end++;
  }
  // A prompt box: rules right above and below.
  if (start > 0 &&
      _rule.hasMatch(lines[start - 1]) &&
      end + 1 < lines.length &&
      _rule.hasMatch(lines[end + 1])) {
    return null;
  }
  // A question sits at the bottom: at most a few hint lines follow it, and
  // no prompt box.
  final after = lines.sublist(end + 1).where((line) => line.trim().isNotEmpty);
  if (after.length > 4 || after.any(_promptLine.hasMatch)) return null;

  // Choices start at the cursor's text column; deeper lines continue them.
  final labels = <String>[];
  final starts = <int>[];
  var selected = -1;
  for (var i = start; i <= end; i++) {
    final line = lines[i];
    final isStart = _cursorLine.hasMatch(line) ? true : _indent(line) == column;
    if (isStart) {
      if (i == cursor) selected = labels.length;
      labels.add(_cursorLine.firstMatch(line)?.group(4) ?? line.trim());
      starts.add(i);
    } else if (labels.isNotEmpty) {
      labels[labels.length - 1] = '${labels.last} ${line.trim()}';
    }
  }
  if (selected < 0) return null;

  var first = 0;
  var last = labels.length - 1;
  final numbers = [
    for (final label in labels)
      int.tryParse(_numbered.firstMatch(label)?.group(1) ?? '')
  ];
  final numbered = numbers[selected] != null;
  if (numbered) {
    // The run of consecutive numbers around the cursor, starting at 1.
    first = selected;
    while (first > 0 &&
        numbers[first - 1] != null &&
        numbers[first - 1] == numbers[first]! - 1) {
      first--;
    }
    last = selected;
    while (last + 1 < labels.length &&
        numbers[last + 1] != null &&
        numbers[last + 1] == numbers[last]! + 1) {
      last++;
    }
    if (numbers[first] != 1) return null;
  }
  if (last - first < 1) return null;

  String? hint;
  for (final line in after) {
    if (_footer.hasMatch(line)) {
      hint = line.trim();
      break;
    }
  }
  if (!numbered && hint == null) return null;

  final options = [
    for (var i = first; i <= last; i++)
      AgentDialogOption(_cleanLabel(labels[i]), number: numbers[i]),
  ];
  if (options.any((option) => option.label.isEmpty)) return null;

  // The question: the nearest line ending in "?" above the choices, else the
  // nearest text. The lines above it, up to a rule, are its context.
  final top = starts[first];
  var floor = top - 14 < 0 ? 0 : top - 14;
  for (var i = top - 1; i >= floor; i--) {
    if (_rule.hasMatch(lines[i])) {
      floor = i + 1;
      break;
    }
  }
  var questionAt = -1;
  for (var i = top - 1; i >= floor; i--) {
    if (lines[i].trim().endsWith('?')) {
      questionAt = i;
      break;
    }
  }
  if (questionAt < 0) {
    for (var i = top - 1; i >= floor && i >= top - 3; i--) {
      if (lines[i].trim().isNotEmpty) {
        questionAt = i;
        break;
      }
    }
  }
  final question = questionAt < 0 ? '' : lines[questionAt].trim();
  final context = [
    for (var i = floor; i < top; i++)
      if (i != questionAt && lines[i].trim().isNotEmpty) lines[i].trimRight(),
  ];
  return AgentDialog(
    question: question.isEmpty ? '¿Qué respondés?' : _clip(question, 300),
    options: options,
    selected: selected - first,
    context: _clip(_dedent(context).join('\n'), 1500),
    hint: hint,
  );
}

/// Drops the borders of a boxed dialog, keeping the text in its column.
String _unbox(String line) {
  var text = line.trimRight();
  if (text.endsWith('│') || text.endsWith('┃')) {
    text = text.substring(0, text.length - 1).trimRight();
  }
  final border = RegExp(r'^(\s*)[│┃]').firstMatch(text);
  if (border != null) {
    text = '${border.group(1)} ${text.substring(border.end)}';
  }
  return text;
}

int _indent(String line) => line.length - line.trimLeft().length;

/// Column where the text after a selection cursor starts.
int _textColumn(String line) {
  final match = _cursorLine.firstMatch(line)!;
  return match.group(1)!.length +
      match.group(2)!.length +
      match.group(3)!.length;
}

String _cleanLabel(String label) {
  var text = label.trim();
  final number = _numbered.firstMatch(text);
  if (number != null) text = number.group(2)!.trim();
  text =
      text.replaceFirst(RegExp(r'\s*\(?\besc\)?$', caseSensitive: false), '');
  return _clip(text.replaceAll(RegExp(r'\s+'), ' ').trim(), 200);
}

List<String> _dedent(List<String> lines) {
  if (lines.isEmpty) return lines;
  final margin = lines.map(_indent).reduce((a, b) => a < b ? a : b);
  return [for (final line in lines) line.substring(margin)];
}

String _clip(String text, int limit) =>
    text.length <= limit ? text : '${text.substring(0, limit)}…';
