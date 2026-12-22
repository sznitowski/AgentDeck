import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Delivers the text that Windows types into the terminal.
///
/// xterm 4.0.0 opens its text input connection without a view id, which
/// Flutter's Windows engine refuses, so on Windows the terminal view runs with
/// `hardwareKeyboardOnly`. In that mode xterm types the character of each key
/// event itself, and that goes wrong for text that Windows composes: a dead
/// accent key reports its accent, so ´ then o typed "´ó", and Alt+126 sends ~
/// with no key event of its own, so it was lost.
///
/// This widget opens the connection itself, with the view id, while
/// [focusNode] has focus and [enabled] is true. The key filter that [builder]
/// passes to the terminal view leaves the key events that type text
/// unhandled, so the engine sends their text here, as it does for text
/// fields. Enter, Backspace, the arrows, and Ctrl or Alt shortcuts stay with
/// xterm. AltGr arrives as Ctrl+Alt, so AltGr text such as @ or ~ comes here
/// too.
class TerminalTextInput extends StatefulWidget {
  const TerminalTextInput(
      {super.key,
      required this.focusNode,
      required this.enabled,
      required this.onText,
      required this.builder});

  /// The terminal view's focus node.
  final FocusNode focusNode;

  /// Whether the terminal accepts input.
  final bool enabled;

  /// Receives the typed text, ready to send to the shell.
  final ValueChanged<String> onText;

  /// Builds the terminal view, which must use the given key filter as its
  /// `onKeyEvent`.
  final Widget Function(
      BuildContext context, FocusOnKeyEventCallback onKeyEvent) builder;

  @override
  State<TerminalTextInput> createState() => _TerminalTextInputState();
}

class _TerminalTextInputState extends State<TerminalTextInput>
    with TextInputClient
    implements DeltaTextInputClient {
  static const _empty =
      TextEditingValue(selection: TextSelection.collapsed(offset: 0));

  TextInputConnection? _connection;
  TextEditingValue _value = _empty;
  int? _viewId;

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
      if (_open) return;
      _value = _empty;
      _connection = TextInput.attach(
          this,
          TextInputConfiguration(
              viewId: _viewId,
              inputAction: TextInputAction.none,
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              enableDeltaModel: true))
        ..setEditingState(_value);
    } else {
      _close();
    }
  }

  void _close() {
    if (_open) _connection!.close();
    _connection = null;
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
      return KeyEventResult.ignored;
    }
    final keyboard = HardwareKeyboard.instance;
    if (keyboard.isMetaPressed ||
        keyboard.isControlPressed != keyboard.isAltPressed) {
      return KeyEventResult.ignored;
    }
    // Not handled, and not offered to the widgets above either, so the engine
    // sends the text to the connection.
    return KeyEventResult.skipRemainingHandlers;
  }

  static bool _composing(TextEditingValue value) => value.composing.isValid;

  static String _committed(TextEditingValue value) => _composing(value)
      ? value.text.substring(0, value.composing.start)
      : value.text;

  /// Sends the text that [next] commits beyond the current value. Once
  /// nothing is being composed the platform's copy is emptied again, so it
  /// never grows; a dead key or an IME keeps it while composing.
  void _accept(TextEditingValue next) {
    final sent = _committed(_value);
    final committed = _committed(next);
    if (committed.length > sent.length && committed.startsWith(sent)) {
      widget.onText(committed.substring(sent.length));
    }
    if (_composing(next) || next.text.isEmpty) {
      _value = next;
    } else {
      _value = _empty;
      _connection?.setEditingState(_empty);
    }
  }

  @override
  void updateEditingValueWithDeltas(List<TextEditingDelta> textEditingDeltas) {
    for (final delta in textEditingDeltas) {
      if (delta.oldText == _value.text) {
        _accept(delta.apply(_value));
      } else if (delta is TextEditingDeltaInsertion &&
          !delta.composing.isValid) {
        // The engine made this delta before it applied the last reset, which
        // only happens when keys arrive faster than the reset; its inserted
        // text has not been sent yet.
        widget.onText(delta.textInserted);
      }
    }
  }

  @override
  void updateEditingValue(TextEditingValue value) => _accept(value);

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
    _value = _empty;
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _filterKey);
}
