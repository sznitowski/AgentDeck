import 'dart:async';

import 'package:flutter/material.dart';
import 'package:xterm/xterm.dart' show TerminalKey;

/// The keys that the iPhone keyboard lacks, plus Enter and Delete, always in
/// sight above it. Delete and the arrows repeat while held.
class TerminalKeyBar extends StatelessWidget {
  const TerminalKeyBar(
      {super.key,
      required this.onKey,
      required this.onInterrupt,
      required this.onPaste,
      required this.onCopy,
      required this.ctrl,
      required this.onCtrl,
      required this.corrections,
      required this.onCorrections});

  final ValueChanged<TerminalKey> onKey;
  final VoidCallback onInterrupt;
  final VoidCallback onPaste;
  final VoidCallback onCopy;

  /// Whether Ctrl applies to the next key.
  final bool ctrl;
  final VoidCallback onCtrl;

  /// Whether the keyboard corrects words, or null where that cannot be chosen.
  final bool? corrections;
  final VoidCallback onCorrections;

  @override
  Widget build(BuildContext context) {
    Widget key(String label, TerminalKey key,
            {IconData? icon, bool repeats = false, bool main = false}) =>
        _KeyButton(
            label: label,
            icon: icon,
            repeats: repeats,
            main: main,
            onPressed: () => onKey(key));
    final corrections = this.corrections;
    return Material(
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.all(3),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Row(children: [
              Expanded(flex: 2, child: key('Esc', TerminalKey.escape)),
              Expanded(flex: 2, child: key('Tab', TerminalKey.tab)),
              Expanded(
                  flex: 2,
                  child: _KeyButton(label: 'Ctrl+C', onPressed: onInterrupt)),
              Expanded(
                  flex: 3,
                  child: key('Borrar', TerminalKey.backspace,
                      icon: Icons.backspace_outlined, repeats: true)),
              Expanded(
                  flex: 3,
                  child: key('Enter', TerminalKey.enter,
                      icon: Icons.keyboard_return, main: true)),
            ]),
            Row(children: [
              for (final (label, value, icon) in const [
                ('Izquierda', TerminalKey.arrowLeft, Icons.arrow_back),
                ('Arriba', TerminalKey.arrowUp, Icons.arrow_upward),
                ('Abajo', TerminalKey.arrowDown, Icons.arrow_downward),
                ('Derecha', TerminalKey.arrowRight, Icons.arrow_forward),
              ])
                Expanded(
                    child: _KeyButton(
                        label: label,
                        icon: icon,
                        iconOnly: true,
                        repeats: true,
                        onPressed: () => onKey(value))),
              Expanded(
                  flex: 2,
                  child: _KeyButton(label: 'Pegar', onPressed: onPaste)),
              PopupMenuButton<VoidCallback>(
                key: const Key('terminal-more-keys'),
                tooltip: 'Más teclas',
                requestFocus: false,
                icon: Icon(Icons.more_horiz,
                    color: ctrl ? Theme.of(context).colorScheme.primary : null),
                onSelected: (action) => action(),
                itemBuilder: (_) => [
                  CheckedPopupMenuItem(
                      value: onCtrl,
                      checked: ctrl,
                      child: const Text('Ctrl con la próxima tecla')),
                  PopupMenuItem(
                      value: onCopy, child: const Text('Copiar la selección')),
                  if (corrections != null)
                    CheckedPopupMenuItem(
                        value: onCorrections,
                        checked: corrections,
                        child: const Text('Autocorrector')),
                ],
              ),
            ]),
          ]),
        ),
      ),
    );
  }
}

class _KeyButton extends StatefulWidget {
  const _KeyButton(
      {required this.label,
      required this.onPressed,
      this.icon,
      this.iconOnly = false,
      this.repeats = false,
      this.main = false});

  final String label;
  final VoidCallback onPressed;
  final IconData? icon;
  final bool iconOnly;
  final bool repeats;
  final bool main;

  @override
  State<_KeyButton> createState() => _KeyButtonState();
}

class _KeyButtonState extends State<_KeyButton> {
  Timer? _repeat;

  void _stop() {
    _repeat?.cancel();
    _repeat = null;
  }

  @override
  void dispose() {
    _stop();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final icon = widget.icon;
    final color = widget.main ? scheme.onPrimary : scheme.onSurface;
    return Padding(
      padding: const EdgeInsets.all(3),
      child: Semantics(
        button: true,
        label: widget.label,
        excludeSemantics: true,
        onTap: widget.onPressed,
        child: Material(
          key: Key('terminal-key-${widget.label}'),
          color: widget.main ? scheme.primary : scheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(10),
          clipBehavior: Clip.antiAlias,
          child: GestureDetector(
            onLongPressStart: widget.repeats
                ? (_) {
                    widget.onPressed();
                    _stop();
                    _repeat = Timer.periodic(const Duration(milliseconds: 70),
                        (_) => widget.onPressed());
                  }
                : null,
            onLongPressEnd: widget.repeats ? (_) => _stop() : null,
            onLongPressCancel: widget.repeats ? _stop : null,
            child: InkWell(
              canRequestFocus: false,
              excludeFromSemantics: true,
              onTap: widget.onPressed,
              child: SizedBox(
                height: 44,
                child: Center(
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: Row(mainAxisSize: MainAxisSize.min, children: [
                      if (icon != null) Icon(icon, size: 20, color: color),
                      if (icon != null && !widget.iconOnly)
                        const SizedBox(width: 6),
                      if (!widget.iconOnly)
                        Text(widget.label,
                            style: TextStyle(
                                color: color, fontWeight: FontWeight.w600)),
                    ]),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
