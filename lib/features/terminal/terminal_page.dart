import 'dart:async';

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:xterm/xterm.dart' as xterm;

import '../../core/domain/profiles.dart';
import '../../shared/scroll_behavior.dart';
import '../connections/application/ssh_connection_service.dart';
import '../connections/domain/ssh_models.dart';
import '../copilot/application/copilot_service.dart';
import '../copilot/domain/copilot_models.dart';
import '../copilot/presentation/copilot_panel.dart';
import 'application/terminal_controller.dart';
import 'terminal_output_filter.dart';
import 'terminal_key_bar.dart';
import 'terminal_text_input.dart';
import '../tmux/application/tmux_service.dart';
import '../tmux/domain/tmux_models.dart';

/// Whether the key toolbar starts visible on [platform]. The toolbar stands
/// in for the Esc, Tab, Ctrl and arrow keys that the iPhone keyboard lacks; a
/// computer keyboard has them, so on desktop the toolbar starts hidden. The
/// app bar button shows it on every platform.
bool keyToolbarVisibleByDefault(TargetPlatform platform) => switch (platform) {
      TargetPlatform.windows ||
      TargetPlatform.linux ||
      TargetPlatform.macOS =>
        false,
      _ => true,
    };

/// Whether the terminal opens its own text input connection on [platform]
/// instead of xterm's.
///
/// xterm 4.0.0 opens the platform text input connection without a view id,
/// and Flutter's Windows engine refuses it ("Could not set client, view ID is
/// null"). Letters then never reached the shell, while Ctrl shortcuts, which
/// travel as key events, still did. On Windows xterm runs with
/// `hardwareKeyboardOnly` and [TerminalTextInput] opens the connection with
/// the view id, so Windows delivers typed text, dead-key accents, AltGr
/// characters and Alt codes the way it does to text fields.
///
/// On the iPhone, xterm's connection opens but loses Delete and turns Return
/// into a line feed; see [TerminalTextInput].
bool terminalReplacesXtermTextInput(TargetPlatform platform) =>
    platform == TargetPlatform.windows || platform == TargetPlatform.iOS;

/// Whether [line], where the cursor is, asks for a password: the keyboard must
/// not correct it.
bool asksForPassword(String line) => _passwordPrompt.hasMatch(line);

final _passwordPrompt = RegExp(
    r'(password|passphrase|contraseña|clave)[^:]*:\s*$',
    caseSensitive: false);

/// Pasted text as a terminal sends it: a carriage return per line, and no
/// escape sequences, which could end the paste early and run what follows.
String terminalPasteText(String text) =>
    text.replaceAll(RegExp(r'\r\n|\n'), '\r').replaceAll('\x1b', '');

/// Terminal shortcuts for [platform], or null to keep xterm's defaults.
///
/// xterm binds Ctrl+A to select all on Windows and Linux, which keeps it from
/// the shell, where Ctrl+A moves to the start of the line. There select all
/// moves to Ctrl+Shift+A, as in Windows Terminal. Copy stays on Ctrl+Shift+C
/// because Ctrl+C interrupts the running command, and paste works with
/// Ctrl+V and Ctrl+Shift+V. Apple platforms keep the Cmd shortcuts.
Map<ShortcutActivator, Intent>? terminalShortcutsFor(TargetPlatform platform) =>
    switch (platform) {
      TargetPlatform.windows || TargetPlatform.linux => _pcTerminalShortcuts,
      _ => null,
    };

const Map<ShortcutActivator, Intent> _pcTerminalShortcuts = {
  SingleActivator(LogicalKeyboardKey.keyC, control: true, shift: true):
      CopySelectionTextIntent.copy,
  SingleActivator(LogicalKeyboardKey.keyV, control: true):
      PasteTextIntent(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey.keyV, control: true, shift: true):
      PasteTextIntent(SelectionChangedCause.keyboard),
  SingleActivator(LogicalKeyboardKey.keyA, control: true, shift: true):
      SelectAllTextIntent(SelectionChangedCause.keyboard),
};

/// Shell input that moves a new shell to [directory], or null when the path
/// is not a plain absolute path. Paths are validated, and quoted anyway.
String? shellCdCommand(String directory) => validWorkingDirectory(directory)
    ? "cd '${directory.replaceAll("'", r"'\''")}'\r"
    : null;

/// Window width from which the copilot opens beside the terminal instead of
/// on its own page.
const copilotSidePanelMinWidth = 1000.0;

class TerminalPage extends StatefulWidget {
  const TerminalPage(
      {super.key,
      required this.profile,
      required this.connection,
      this.tmux,
      this.sessionName,
      this.initialDirectory,
      this.copilot})
      : assert((tmux == null) == (sessionName == null));
  final ServerProfile profile;
  final SshConnectionService connection;
  final TmuxService? tmux;
  final String? sessionName;

  /// Folder a new shell moves to after it opens (shells only, not tmux).
  final String? initialDirectory;

  /// Agent session the copilot reads; shows the copilot button when set.
  final CopilotTarget? copilot;

  @override
  State<TerminalPage> createState() => _TerminalPageState();
}

class _TerminalPageState extends State<TerminalPage> {
  late final TerminalController _connectionTerminal;
  late final xterm.Terminal _terminal;
  late final xterm.TerminalController _viewController;
  final _outputFilter = TerminalOutputFilter();
  final _terminalFocus = FocusNode();
  final _terminalScroll = ScrollController();
  StreamSubscription<String>? _outputSubscription;
  StreamSubscription<TerminalStatus>? _statusSubscription;
  TerminalStatus _status = TerminalStatus.opening;
  final _input = GlobalKey<TerminalTextInputState>();
  bool _ctrl = false;

  /// Whether the phone's keyboard corrects words: from the start only when
  /// writing to an agent.
  late bool _corrections = widget.copilot != null;
  bool _password = false;
  bool _toolbarVisible = keyToolbarVisibleByDefault(defaultTargetPlatform);
  String? _errorCategory;
  bool _copilotOpen = false;
  CopilotService? _copilotService;

  CopilotService get _copilot =>
      _copilotService ??= CopilotService(connection: widget.connection);

  @override
  void initState() {
    super.initState();
    _connectionTerminal = TerminalController(widget.connection,
        openSession: widget.tmux == null
            ? null
            : (columns, rows) =>
                widget.tmux!.attach(widget.sessionName!, columns, rows));
    _viewController = xterm.TerminalController();
    _terminal = xterm.Terminal(
      maxLines: 2000,
      onOutput: (data) {
        unawaited(_send(data));
      },
      onResize: (columns, rows, _, __) =>
          _connectionTerminal.resize(columns, rows),
    );
    _outputSubscription = _connectionTerminal.output.listen((data) {
      _terminal.write(_outputFilter.filter(data));
      final buffer = _terminal.buffer;
      final password =
          asksForPassword(buffer.lines[buffer.absoluteCursorY].toString());
      if (password != _password && mounted) {
        setState(() => _password = password);
      }
    });
    _statusSubscription = _connectionTerminal.statuses.listen((status) {
      if (mounted) setState(() => _status = status);
    });
    unawaited(_open());
  }

  Future<void> _open() async {
    try {
      await _connectionTerminal.open(
          columns: _terminal.viewWidth, rows: _terminal.viewHeight);
      final directory = widget.initialDirectory;
      final cd = directory == null ? null : shellCdCommand(directory);
      if (widget.tmux == null && cd != null) {
        await _connectionTerminal.send(cd);
      }
    } on TmuxFailure catch (failure) {
      if (mounted)
        setState(() {
          _errorCategory = failure.kind;
          _status = TerminalStatus.failed;
        });
    } on SshFailure catch (failure) {
      if (mounted)
        setState(() {
          _errorCategory = failure.kind.name;
          _status = TerminalStatus.failed;
        });
    } catch (_) {
      if (mounted)
        setState(() {
          _errorCategory = 'protocol';
          _status = TerminalStatus.failed;
        });
    }
  }

  Future<void> _reconnect() async {
    if (mounted) setState(() => _status = TerminalStatus.opening);
    try {
      await widget.connection.reconnect(
          widget.profile, const ReconnectPolicy(enabled: true, maxAttempts: 2));
      await _open();
    } on SshFailure catch (failure) {
      if (mounted)
        setState(() {
          _errorCategory = failure.kind.name;
          _status = TerminalStatus.failed;
        });
    }
  }

  Future<void> _detach() async {
    await _connectionTerminal.close();
    if (mounted) Navigator.pop(context);
  }

  Future<void> _send(String data) async {
    if (_ctrl) {
      setState(() => _ctrl = false);
      if (data.length == 1) {
        final code = data.toUpperCase().codeUnitAt(0);
        if (code >= 64 && code <= 95) {
          await _connectionTerminal.send(String.fromCharCode(code & 31));
          return;
        }
      }
    }
    await _connectionTerminal.send(data);
  }

  /// A key of the toolbar.
  void _key(xterm.TerminalKey key, {bool ctrl = false}) {
    _input.currentState?.forget();
    _terminal.keyInput(key, ctrl: ctrl || _ctrl);
    if (_ctrl) setState(() => _ctrl = false);
    _scrollToPrompt();
  }

  /// As xterm does for its own typing.
  void _scrollToPrompt() {
    if (_terminalScroll.hasClients) {
      _terminalScroll.jumpTo(_terminalScroll.position.maxScrollExtent);
    }
  }

  void _edit(int deletions, String text) {
    for (var i = 0; i < deletions; i++) {
      _terminal.keyInput(xterm.TerminalKey.backspace);
    }
    if (text.isNotEmpty) {
      // With Ctrl on, the shell gets a shortcut and not this text.
      if (_ctrl) _input.currentState?.forget();
      _terminal.textInput(text);
    }
    _scrollToPrompt();
  }

  void _enter() {
    _terminal.keyInput(xterm.TerminalKey.enter);
    _scrollToPrompt();
  }

  void _pasteText(String text) {
    _input.currentState?.forget();
    _terminal.paste(terminalPasteText(text));
    _scrollToPrompt();
  }

  Future<void> _copy() async {
    final selection = _viewController.selection;
    if (selection == null) return;
    final text = _terminal.buffer.getText(selection);
    await Clipboard.setData(ClipboardData(text: text));
    _viewController.clearSelection();
  }

  Future<void> _paste() async {
    final value = await Clipboard.getData(Clipboard.kTextPlain);
    final text = value?.text;
    if (text == null || text.isEmpty || !mounted) return;
    _pasteText(text);
  }

  @override
  void dispose() {
    unawaited(_outputSubscription?.cancel());
    unawaited(_statusSubscription?.cancel());
    unawaited(_connectionTerminal.close());
    _viewController.dispose();
    _terminalFocus.dispose();
    _terminalScroll.dispose();
    super.dispose();
  }

  Widget _terminalView(bool active, {FocusOnKeyEventCallback? onKeyEvent}) =>
      xterm.TerminalView(_terminal,
          controller: _viewController,
          focusNode: _terminalFocus,
          scrollController: _terminalScroll,
          autofocus: true,
          readOnly: !active,
          hardwareKeyboardOnly:
              terminalReplacesXtermTextInput(defaultTargetPlatform),
          onKeyEvent: onKeyEvent,
          shortcuts: terminalShortcutsFor(defaultTargetPlatform));

  void _toggleCopilot(bool wide) {
    final target = widget.copilot;
    if (target == null) return;
    if (wide) {
      setState(() => _copilotOpen = !_copilotOpen);
      return;
    }
    Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => CopilotPage(target: target, service: _copilot)));
  }

  @override
  Widget build(BuildContext context) {
    final active = _status == TerminalStatus.active;
    final wide = MediaQuery.sizeOf(context).width >= copilotSidePanelMinWidth;
    final copilot = widget.copilot;
    final copilotBeside = copilot != null && _copilotOpen && wide;
    return Scaffold(
      appBar:
          AppBar(title: Text('${widget.profile.name} · Terminal'), actions: [
        if (copilot != null)
          IconButton(
              key: const Key('terminal-copilot'),
              tooltip: 'Copiloto',
              isSelected: copilotBeside,
              onPressed: () => _toggleCopilot(wide),
              icon: const Icon(Icons.auto_awesome_outlined),
              selectedIcon: const Icon(Icons.auto_awesome)),
        if (widget.tmux != null)
          TextButton(onPressed: _detach, child: const Text('Detach')),
        IconButton(
            onPressed: () => setState(() => _toolbarVisible = !_toolbarVisible),
            tooltip: _toolbarVisible ? 'Hide key toolbar' : 'Show key toolbar',
            icon: Icon(_toolbarVisible ? Icons.keyboard_hide : Icons.keyboard)),
        if (widget.profile.environment == Environment.production)
          const Padding(
              padding: EdgeInsets.all(12),
              child: Center(
                  child: Text('PRODUCTION',
                      style: TextStyle(fontWeight: FontWeight.bold)))),
      ]),
      body: Row(children: [
        Expanded(child: _terminalColumn(active)),
        if (copilotBeside) ...[
          const VerticalDivider(width: 1),
          SizedBox(
              width: 420,
              child: CopilotPanel(
                  target: copilot,
                  service: _copilot,
                  onClose: () => setState(() => _copilotOpen = false))),
        ],
      ]),
    );
  }

  Widget _terminalColumn(bool active) => Column(children: [
        if (!active)
          MaterialBanner(
              content: Text(_status == TerminalStatus.opening
                  ? 'Opening shell…'
                  : _status == TerminalStatus.failed
                      ? 'Shell/PTY unavailable (${_errorCategory ?? 'protocol'}). A new connection opens a new shell.'
                      : widget.tmux == null
                          ? 'CONNECTION LOST. Previous shell cannot be resumed. Reconnect opens a new shell.'
                          : 'CONNECTION LOST. Remote tmux session may continue. Reconnect verifies it before Resume.'),
              actions: [
                if (_status != TerminalStatus.opening)
                  TextButton(
                      onPressed: _reconnect, child: const Text('Reconnect')),
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Close'))
              ]),
        Expanded(
            child: TextSelectionScrollConfiguration(
                child: terminalReplacesXtermTextInput(defaultTargetPlatform)
                    ? TerminalTextInput(
                        key: _input,
                        focusNode: _terminalFocus,
                        enabled: active,
                        touch: defaultTargetPlatform == TargetPlatform.iOS,
                        corrections: _corrections && !_password,
                        onEdit: _edit,
                        onEnter: _enter,
                        onPaste: _pasteText,
                        builder: (context, onKeyEvent) =>
                            _terminalView(active, onKeyEvent: onKeyEvent))
                    : _terminalView(active))),
        if (active && _toolbarVisible)
          TerminalKeyBar(
            onKey: _key,
            onInterrupt: () => _key(xterm.TerminalKey.keyC, ctrl: true),
            onPaste: _paste,
            onCopy: _copy,
            ctrl: _ctrl,
            onCtrl: () => setState(() => _ctrl = !_ctrl),
            corrections: defaultTargetPlatform == TargetPlatform.iOS
                ? _corrections
                : null,
            onCorrections: () => setState(() => _corrections = !_corrections),
          ),
      ]);
}
