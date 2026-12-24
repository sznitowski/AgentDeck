import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// What the Return key of a message box does. On the iPhone it sends. Elsewhere
/// it stays a new line for Shift+Enter, and [ChatReturn] takes Enter.
TextInputAction get chatReturnAction =>
    defaultTargetPlatform == TargetPlatform.iOS
        ? TextInputAction.send
        : TextInputAction.newline;

/// Sends the message in [child] with Enter on a physical keyboard; Shift+Enter
/// adds a line.
class ChatReturn extends StatelessWidget {
  const ChatReturn({super.key, required this.onSend, required this.child});

  final VoidCallback onSend;
  final Widget child;

  @override
  Widget build(BuildContext context) => Focus(
      canRequestFocus: false,
      skipTraversal: true,
      onKeyEvent: (_, event) {
        final enter = event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter;
        if (!enter || HardwareKeyboard.instance.isShiftPressed) {
          return KeyEventResult.ignored;
        }
        if (event is KeyDownEvent) onSend();
        return KeyEventResult.handled;
      },
      child: child);
}
