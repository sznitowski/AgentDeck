import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Lets a mouse drag scroll lists and pull to refresh, as a finger does on
/// the iPhone. Flutter leaves the mouse out of drag scrolling on desktop, so
/// without this the Windows build only scrolls with the wheel and cannot
/// refresh the screens that refresh by pulling down.
class AgentDeckScrollBehavior extends MaterialScrollBehavior {
  const AgentDeckScrollBehavior();

  @override
  Set<PointerDeviceKind> get dragDevices =>
      {...super.dragDevices, PointerDeviceKind.mouse};
}

/// Keeps Flutter's default where text is selected with a mouse drag (the
/// terminal and the file editor): there the wheel scrolls and a drag selects.
class TextSelectionScrollConfiguration extends StatelessWidget {
  const TextSelectionScrollConfiguration({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => ScrollConfiguration(
        behavior: ScrollConfiguration.of(context)
            .copyWith(dragDevices: const MaterialScrollBehavior().dragDevices),
        child: child,
      );
}
