import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Turns what a keyboard types into what the shell must receive.
///
/// xterm 4.0.0 opens a text input connection of its own, which fails in two
/// platforms, so its view runs with `hardwareKeyboardOnly` and this widget
/// opens the connection instead, while [focusNode] has focus and [enabled] is
/// true.
///
/// **iPhone** ([touch]). The on-screen keyboard sends no key events: it only
/// edits the text that the app holds.
/// - Delete removes the character before the cursor. xterm leaves its text
///   empty after each letter, so there was nothing to remove and iOS reported
///   nothing. Here some [_padding] always comes before the typed text.
/// - Return inserts a line feed. xterm typed it as is, but a terminal's Enter
///   is a carriage return: a line feed is Ctrl+J, which Claude Code takes as a
///   new line in the message. Here a line feed alone is an Enter.
/// - The corrector, the predictions and dictation replace text that was
///   already typed. The words typed since the last Enter are kept, so a
///   replacement becomes the deletions and the text that lead to it.
///
/// **Windows.** The engine refuses a connection without a view id. Typing by
/// key events instead goes wrong for text that Windows composes: a dead accent
/// key reports its accent, so ´ then o typed "´ó", and Alt+126 sends ~ with no
/// key event of its own.
///
/// The key filter that [builder] passes to the terminal view leaves the key
/// events that type text unhandled, so the engine sends their text here, as it
/// does for text fields. With a physical keyboard, Enter, Backspace, the
/// arrows, and Ctrl or Alt shortcuts stay with xterm. AltGr arrives as
/// Ctrl+Alt, so AltGr text such as @ or ~ comes here too.
class TerminalTextInput extends StatefulWidget {
  const TerminalTextInput(
      {super.key,
      required this.focusNode,
      required this.enabled,
      this.touch = false,
      this.corrections = false,
      required this.onEdit,
      required this.onEnter,
      required this.onPaste,
      required this.builder});

  /// The terminal view's focus node.
  final FocusNode focusNode;

  /// Whether the terminal accepts input.
  final bool enabled;

  /// Whether the text comes from an on-screen keyboard.
  final bool touch;

  /// Whether the keyboard may correct and predict words. It helps to write to
  /// an agent and gets in the way of a command or a password.
  final bool corrections;

  /// Asks to delete that many characters before the cursor and type the text.
  final void Function(int deletions, String text) onEdit;

  final VoidCallback onEnter;

  /// Receives text with line breaks that arrived at once: pasted or dictated,
  /// so its breaks are not Enters.
  final ValueChanged<String> onPaste;

  /// Builds the terminal view, which must use the given key filter as its
  /// `onKeyEvent`.
  final Widget Function(
      BuildContext context, FocusOnKeyEventCallback onKeyEvent) builder;

  @override
  State<TerminalTextInput> createState() => TerminalTextInputState();
}

class TerminalTextInputState extends State<TerminalTextInput>
    with TextInputClient
    implements DeltaTextInputClient {
  /// Something to delete when nothing typed is left, such as a command from
  /// the history. Long, because each refill interrupts a held Delete.
  static final _padding = ' ' * 200;

  /// Most characters that one step of a held Delete removes from the padding.
  /// iOS may take it as one long word.
  static const _paddingStep = 5;

  /// How much typed text is kept for the corrector.
  static const _maxKept = 1000;

  TextInputConnection? _connection;

  /// The text the platform should have.
  TextEditingValue _value = TextEditingValue.empty;

  /// The text before the current composition, which the shell has not received.
  String? _beforeComposing;
  int? _viewId;
  PointerDownEvent? _tap;

  TextEditingValue get _start => _collapsed(widget.touch ? _padding : '');

  static TextEditingValue _collapsed(String text) => TextEditingValue(
      text: text, selection: TextSelection.collapsed(offset: text.length));

  @override
  void initState() {
    super.initState();
    widget.focusNode.addListener(_sync);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _viewId = View.of(context).viewId;
    _sync();
  }

  @override
  void didUpdateWidget(TerminalTextInput oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.focusNode != widget.focusNode) {
      oldWidget.focusNode.removeListener(_sync);
      widget.focusNode.addListener(_sync);
    }
    if (oldWidget.corrections != widget.corrections && _open) {
      // Replaces the open connection without hiding the keyboard.
      _attach();
    }
    _sync();
  }

  @override
  void dispose() {
    widget.focusNode.removeListener(_sync);
    _close();
    super.dispose();
  }

  bool get _open => _connection?.attached ?? false;

  void _sync() {
    if (widget.enabled && widget.focusNode.hasFocus) {
      if (!_open) _attach();
    } else {
      _close();
    }
  }

  void _attach() {
    _beforeComposing = null;
    _value = _start;
    final connection = _connection = TextInput.attach(
        this,
        TextInputConfiguration(
            viewId: _viewId,
            // On iOS any other action arrives before the text typed just
            // before it. This one comes as a line feed, in order.
            inputAction:
                widget.touch ? TextInputAction.newline : TextInputAction.none,
            keyboardAppearance: Brightness.dark,
            autocorrect: widget.corrections,
            enableSuggestions: widget.corrections,
            smartDashesType: SmartDashesType.disabled,
            smartQuotesType: SmartQuotesType.disabled,
            enableIMEPersonalizedLearning: false,
            enableDeltaModel: true))
      ..setEditingState(_value);
    if (widget.touch) connection.show();
  }

  void _close() {
    if (_open) _connection!.close();
    _connection = null;
  }

  /// Shows the on-screen keyboard, also if it was dismissed.
  void _showKeyboard() {
    if (!widget.enabled) return;
    if (_open) {
      _connection!.show();
    } else {
      widget.focusNode.requestFocus();
      _sync();
    }
  }

  /// Forgets the typed text, because the shell's cursor is no longer after it.
  /// To be called when anything else than this widget types.
  void forget() {
    _beforeComposing = null;
    if (_value == _start) return;
    _value = _start;
    if (_open) _connection!.setEditingState(_value);
  }

  /// Leaves a key event that types text to the text input, as long as the
  /// connection is open; otherwise xterm types the event's character, as it
  /// did before this widget existed.
  KeyEventResult _filterKey(FocusNode node, KeyEvent event) {
    if (!_open || event is KeyUpEvent) return KeyEventResult.ignored;
    final character = event.character;
    if (character == null ||
        character.isEmpty ||
        character.runes.any((rune) => rune < 0x20 || rune == 0x7f)) {
      return _leaveToXterm(event);
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed ||
        keyboard.isControlPressed != keyboard.isAltPressed) {
      return _leaveToXterm(event);
    }
    // Not handled, and not offered to the widgets above either, so the engine
    // sends the text to the connection.
    return KeyEventResult.skipRemainingHandlers;
  }

  static final _modifiers = {
    LogicalKeyboardKey.shiftLeft,
    LogicalKeyboardKey.shiftRight,
    LogicalKeyboardKey.controlLeft,
    LogicalKeyboardKey.controlRight,
    LogicalKeyboardKey.altLeft,
    LogicalKeyboardKey.altRight,
    LogicalKeyboardKey.metaLeft,
    LogicalKeyboardKey.metaRight,
    LogicalKeyboardKey.capsLock,
  };

  KeyEventResult _leaveToXterm(KeyEvent event) {
    // While composing, the key belongs to the composition.
    if (_beforeComposing != null) return KeyEventResult.skipRemainingHandlers;
    if (!_modifiers.contains(event.logicalKey)) forget();
    return KeyEventResult.ignored;
  }

  static final _lineBreak = RegExp(r'[\r\n]');

  /// Sends what changed from [before] to [after].
  void _send(String before, String after) {
    if (before == after) return;
    var kept = 0;
    for (final (a, b) in _pairs(before.characters, after.characters)) {
      if (a != b) break;
      kept += a.length;
    }
    final padding = widget.touch ? before.length - before.trimLeft().length : 0;
    final fromPadding = max(0, padding - kept);
    final deletions = min(fromPadding, _paddingStep) +
        before.substring(max(kept, padding)).characters.length;
    final text = after.substring(kept);
    if (!text.contains(_lineBreak)) {
      widget.onEdit(deletions, text);
      return;
    }
    if (deletions > 0) widget.onEdit(deletions, '');
    text == '\n' ? widget.onEnter() : widget.onPaste(text);
  }

  static Iterable<(String, String)> _pairs(
      Iterable<String> a, Iterable<String> b) sync* {
    final (i, j) = (a.iterator, b.iterator);
    while (i.moveNext() && j.moveNext()) {
      yield (i.current, j.current);
    }
  }

  /// Takes a change of the platform's text from [before] to [next].
  void _accept(String before, TextEditingValue next) {
    if (next.composing.isValid) {
      _beforeComposing ??= before;
    } else {
      _send(_beforeComposing ?? before, next.text);
      _beforeComposing = null;
    }
  }

  /// Decides whether the platform's text, which was [before] long, can stay or
  /// must start again.
  void _settle(int before) {
    if (_beforeComposing != null) return;
    final text = _value.text;
    final keeps = widget.touch &&
        text.length >= _padding.length ~/ 2 &&
        text.length <= _padding.length + _maxKept &&
        !text.contains(_lineBreak) &&
        // Without corrections a finished word is not needed, and without it
        // iOS cannot turn two spaces into a full stop.
        (widget.corrections ||
            text.length <= max(before, _padding.length) ||
            !text.endsWith(' '));
    if (!keeps) {
      _value = _start;
      _connection?.setEditingState(_value);
    } else if (_value.selection !=
        TextSelection.collapsed(offset: text.length)) {
      // The shell's cursor does not follow this one.
      _value = _collapsed(text);
      _connection?.setEditingState(_value);
    }
  }

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> textEditingDeltas) {
    final before = _value.text.length;
    for (final delta in textEditingDeltas) {
      final next = delta.apply(TextEditingValue(text: delta.oldText));
      // Otherwise the platform made this change before it applied our last
      // text. It counts, but that text is about to replace it.
      final current = delta.oldText == _value.text;
      // First, because what follows may ask to [forget] it.
      if (current) _value = next;
      _accept(delta.oldText, next);
    }
    _settle(before);
  }

  @override
  void updateEditingValue(TextEditingValue value) {
    final before = _value.text;
    _value = value;
    _accept(before, value);
    _settle(before.length);
  }

  @override
  TextEditingValue? get currentTextEditingValue => _value;

  @override
  AutofillScope? get currentAutofillScope => null;

  @override
  void performAction(TextInputAction action) {}

  @override
  void performPrivateCommand(String action, Map<String, dynamic> data) {}

  @override
  void updateFloatingCursor(RawFloatingCursorPoint point) {}

  @override
  void showAutocorrectionPromptRect(int start, int end) {}

  @override
  void connectionClosed() {
    _connection = null;
    _beforeComposing = null;
  }

  @override
  Widget build(BuildContext context) {
    final view = widget.builder(context, _filterKey);
    if (!widget.touch) return view;
    // xterm 4.0.0 has a callback for taps but never calls it.
    return Listener(
      onPointerDown: (event) => _tap = event,
      onPointerUp: (event) {
        final down = _tap;
        if (down != null &&
            down.pointer == event.pointer &&
            event.timeStamp - down.timeStamp < kLongPressTimeout &&
            (event.position - down.position).distance < kTouchSlop) {
          _showKeyboard();
        }
      },
      child: view,
    );
  }
}
