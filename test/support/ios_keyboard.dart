import 'package:characters/characters.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The iPhone's on-screen keyboard and Flutter's text view on iOS, as the
/// engine's `FlutterTextInputPlugin.mm` (3.47.5) behaves. It edits its own copy
/// of the text and reports each edit; it never sends key events.
class IosKeyboard {
  IosKeyboard(this.tester) {
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, _onCall);
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.textInput, null));
  }

  final WidgetTester tester;
  Map<String, Object?>? config;
  int _client = -1;
  String text = '';
  int _start = 0, _end = 0;
  (int, int)? _marked;
  bool visible = false;
  int resets = 0;

  /// While true, the app's answers wait, as when typing outruns them.
  bool slow = false;
  final _late = <Map<Object?, Object?>>[];

  Future<Object?> _onCall(MethodCall call) async {
    switch (call.method) {
      case 'TextInput.setClient':
        final [client as int, options as Map] = call.arguments as List;
        _client = client;
        config = options.cast<String, Object?>();
        _late.clear();
      case 'TextInput.clearClient':
        _client = -1;
        visible = false;
      case 'TextInput.show':
        visible = true;
      case 'TextInput.hide':
        visible = false;
      case 'TextInput.setEditingState':
        resets++;
        final state = call.arguments as Map<Object?, Object?>;
        slow ? _late.add(state) : _apply(state);
    }
    return null;
  }

  void _apply(Map<Object?, Object?> state) {
    text = state['text']! as String;
    _start = (state['selectionBase']! as int).clamp(0, text.length);
    _end = (state['selectionExtent']! as int).clamp(0, text.length);
    _marked = null;
  }

  /// Delivers the answers held by [slow].
  void catchUp() {
    slow = false;
    _late.forEach(_apply);
    _late.clear();
  }

  Future<void> _report(String before, int from, int to, String inserted) async {
    if (_client == -1) return;
    final state = <String, Object?>{
      'selectionBase': _start,
      'selectionExtent': _end,
      'selectionAffinity': 'TextAffinity.downstream',
      'selectionIsDirectional': false,
      'composingBase': _marked?.$1 ?? -1,
      'composingExtent': _marked?.$2 ?? -1,
    };
    await (config!['enableDeltaModel'] == true
        ? _invoke('TextInputClient.updateEditingStateWithDeltas', {
            'deltas': [
              {
                ...state,
                'oldText': before,
                'deltaText': inserted,
                'deltaStart': from,
                'deltaEnd': to,
              }
            ]
          })
        : _invoke(
            'TextInputClient.updateEditingState', {...state, 'text': text}));
    await tester.pump();
  }

  Future<void> _invoke(String method, Object argument) =>
      tester.binding.defaultBinaryMessenger.handlePlatformMessage(
          SystemChannels.textInput.name,
          SystemChannels.textInput.codec
              .encodeMethodCall(MethodCall(method, [_client, argument])),
          (_) {});

  /// `replaceRange:withText:`
  Future<void> replace(int from, int to, String value) {
    final before = text;
    text = before.replaceRange(from, to, value);
    _start = _end = from + value.length;
    _marked = null;
    return _report(before, from, to, value);
  }

  /// `insertText:`, for a key, a prediction, dictation or pasted text.
  Future<void> insert(String value) => replace(_start, _end, value);

  Future<void> type(String value) async {
    for (final character in value.characters) {
      await insert(character);
    }
  }

  /// `deleteBackward`: with nothing before the cursor it reports nothing.
  Future<void> delete() async {
    if (_start == _end) {
      if (_start == 0) return;
      _start -= text.substring(0, _start).characters.last.length;
    }
    await replace(_start, _end, '');
  }

  /// A held Delete, once it starts to take whole words.
  Future<void> deleteWord() async {
    final kept = text.substring(0, _end).trimRight();
    _start = kept.lastIndexOf(' ') + 1;
    if (_start == _end) return;
    await delete();
  }

  /// The corrector changing the last word.
  Future<void> correct(String wrong, String right) {
    final at = text.lastIndexOf(wrong);
    expect(at, isNonNegative, reason: 'iOS no longer has "$wrong" to correct');
    return replace(at, at + wrong.length, right);
  }

  /// `setMarkedText:selectedRange:`
  Future<void> mark(String value) {
    final before = text;
    final (from, to) = _marked ?? (_start, _end);
    text = before.replaceRange(from, to, value);
    _marked = value.isEmpty ? null : (from, from + value.length);
    _start = _end = from + value.length;
    return _report(before, from, to, value);
  }

  /// Replaces the marked text with its final form.
  Future<void> insertMarked(String value) {
    final (from, to) = _marked!;
    return replace(from, to, value);
  }

  /// The Return key, as `shouldChangeTextInRange:replacementText:` decides.
  Future<void> enter() async {
    final action = config!['inputAction']! as String;
    if (action == 'TextInputAction.newline' ||
        action == 'TextInputAction.none' ||
        action == 'TextInputAction.unspecified') {
      await _invoke('TextInputClient.performAction', 'TextInputAction.newline');
      return insert('\n');
    }
    await _invoke('TextInputClient.performAction', action);
    await tester.pump();
  }
}

/// What a program that edits a line makes of the terminal's bytes: bash, Claude
/// Code, or `sudo` reading a password.
class LineReader {
  String line = '';
  final entered = <String>[];

  void feed(String input) {
    final keys = input.characters.iterator;
    while (keys.moveNext()) {
      switch (keys.current) {
        case '\x7f':
          line = line.characters.skipLast(1).string;
        case '\r':
          entered.add(line);
          line = '';
        case '\n':
          // Ctrl+J, a new line in Claude Code's message.
          line += '⏎';
        case final key:
          line += key;
      }
    }
  }
}
