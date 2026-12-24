import 'dart:async';

import 'package:flutter/material.dart';

import '../../../core/domain/profiles.dart';
import '../../../shared/chat_return.dart';
import '../../copilot/application/copilot_service.dart';
import '../../copilot/domain/copilot_models.dart';
import '../../copilot/presentation/copilot_panel.dart';
import '../../terminal/terminal_page.dart';
import '../../tmux/application/tmux_service.dart';
import '../../tmux/domain/tmux_models.dart';
import '../application/development_service.dart';
import '../application/development_session.dart';
import '../domain/agent_dialog.dart';
import '../domain/development_models.dart';

/// Monospace text that keeps the agent's columns on iOS, Android and Windows.
const devMonospace = TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: ['Menlo', 'Courier', 'Consolas', 'Courier New'],
  fontSize: 12,
  height: 1.25,
);

/// One agent session, live: its conversation or screen, the question it
/// asks as buttons, the supervisor's options and a box to write to it.
/// Nothing reaches the agent unless the owner taps it.
class DevelopmentSessionPage extends StatefulWidget {
  const DevelopmentSessionPage({
    super.key,
    required this.server,
    required this.target,
    required this.title,
    required this.service,
    required this.copilot,
    this.tmuxReferences,
    this.projectId,
    this.interval = devPollInterval,
  });

  final ServerProfile server;
  final CopilotTarget target;

  /// Project name, or the folder when no project matches.
  final String title;
  final DevelopmentService service;
  final CopilotService copilot;

  /// Needed to open the agent's terminal.
  final TmuxSessionRepository? tmuxReferences;
  final String? projectId;
  final Duration interval;

  @override
  State<DevelopmentSessionPage> createState() => _DevelopmentSessionPageState();
}

class _DevelopmentSessionPageState extends State<DevelopmentSessionPage>
    with WidgetsBindingObserver {
  late final DevelopmentSession _session;
  final _input = TextEditingController();
  late bool _showScreen = widget.target.providerId != 'claude';

  @override
  void initState() {
    super.initState();
    _session = DevelopmentSession(
      service: widget.service,
      copilot: widget.copilot,
      target: widget.target,
      interval: widget.interval,
    )..addListener(_changed);
    WidgetsBinding.instance.addObserver(this);
    _session.start();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _session.start();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _session.stop();
    }
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _session
      ..removeListener(_changed)
      ..dispose();
    _input.dispose();
    super.dispose();
  }

  void _show(String message) => ScaffoldMessenger.maybeOf(context)
      ?.showSnackBar(SnackBar(content: Text(message)));

  Future<void> _sendText() async {
    final text = _input.text.trim();
    if (text.isEmpty || _session.acting) return;
    final message = await _session.sendPrompt(text);
    if (!mounted) return;
    if (message == null) {
      // The keyboard stays open, so the next message may be under way.
      if (_input.text.trim() == text) _input.clear();
      _show('Enviado al agente');
    } else {
      _show(message);
    }
  }

  Future<void> _ask() async {
    final text = _input.text.trim();
    if (text.isNotEmpty) _input.clear();
    await _session.propose(text);
  }

  Future<void> _answer(AgentDialog dialog, int option) async {
    final widens = dialog.widensPermissions(option);
    final production = widget.server.environment == Environment.production;
    if (widens || production) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: const Text('¿Confirmás esta respuesta?'),
          content: Text([
            '«${dialog.options[option].label}»',
            if (widens)
              'Esta opción deja que el agente repita acciones parecidas sin '
                  'volver a preguntarte.',
            if (production) 'Este servidor es de producción.',
          ].join('\n\n')),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar')),
            FilledButton(
                key: const Key('dev-confirm-answer'),
                onPressed: () => Navigator.pop(context, true),
                child: const Text('Responder')),
          ],
        ),
      );
      if (confirmed != true) return;
    }
    final message = await _session.answer(option);
    if (message != null && mounted) _show(message);
  }

  Future<void> _interrupt() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Detener al agente?'),
        content: const Text('Se envía Esc: el agente corta lo que está '
            'haciendo. Lo que ya cambió queda como está.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              key: const Key('dev-confirm-interrupt'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Detener')),
        ],
      ),
    );
    if (confirmed != true) return;
    final message = await _session.interrupt();
    if (message != null && mounted) _show(message);
  }

  Future<void> _sendOption(int index, int option, String prompt) async {
    final message = await _session.sendOption(index, option, prompt);
    if (!mounted) return;
    _show(message ?? 'Enviado al agente');
  }

  Future<void> _editOption(int index, int option, String prompt) async {
    final edited = await showDialog<String>(
      context: context,
      builder: (context) => EditPromptDialog(prompt: prompt),
    );
    if (edited != null && edited.trim().isNotEmpty) {
      await _sendOption(index, option, edited);
    }
  }

  void _openCopilot() {
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) =>
          CopilotPage(target: widget.target, service: widget.copilot),
    ));
  }

  Future<void> _openTerminal() async {
    final references = widget.tmuxReferences;
    if (references == null) {
      _show('La terminal no está disponible acá.');
      return;
    }
    final connection = widget.service.connection;
    try {
      final known = await references.forServer(widget.server.id);
      if (!known.any((ref) => ref.remoteName == widget.target.sessionName)) {
        // An AgentDeck session started from another of the owner's devices:
        // recorded here so this device can attach to it.
        await references.save(TmuxSessionReference(
          serverId: widget.server.id,
          remoteName: widget.target.sessionName,
          displayName: '${widget.target.agentName} — ${widget.title}',
          projectId: widget.projectId,
        ));
      }
    } catch (_) {
      _show('No pude registrar la sesión en este dispositivo.');
      return;
    }
    if (!mounted) return;
    _session.stop();
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => TerminalPage(
        profile: widget.server,
        connection: connection,
        tmux: TmuxService(
            connection: connection,
            references: references,
            serverId: widget.server.id),
        sessionName: widget.target.sessionName,
        copilot: widget.target,
      ),
    ));
    if (mounted) _session.start();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final observation = _session.observation;
    return Scaffold(
      appBar: AppBar(
        title: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.title, overflow: TextOverflow.ellipsis),
            Text(widget.target.agentName,
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
        actions: [
          IconButton(
              key: const Key('dev-open-copilot'),
              tooltip: 'Conversación con el copiloto',
              onPressed: _openCopilot,
              icon: const Icon(Icons.forum_outlined)),
          IconButton(
              key: const Key('dev-open-terminal'),
              tooltip: 'Abrir terminal',
              onPressed: _openTerminal,
              icon: const Icon(Icons.terminal)),
        ],
      ),
      body: SafeArea(
        child: Column(children: [
          _statusBar(theme, observation),
          if (_session.error != null)
            MaterialBanner(
              key: const Key('dev-error'),
              content: Text(_session.error!),
              actions: [
                TextButton(
                    onPressed: _session.refresh,
                    child: const Text('Reintentar')),
              ],
            ),
          Expanded(child: _content(theme, observation)),
          _composer(theme),
        ]),
      ),
    );
  }

  Widget _statusBar(ThemeData theme, DevObservation? observation) {
    final scheme = theme.colorScheme;
    final state = observation?.state;
    final (icon, text, color) = switch (state) {
      DevAgentState.working => (Icons.autorenew, 'Trabajando…', scheme.primary),
      DevAgentState.needsAnswer => (
          Icons.help_outline,
          'Te está preguntando algo',
          scheme.tertiary
        ),
      DevAgentState.ready => (
          Icons.check_circle_outline,
          'Listo para el próximo pedido',
          scheme.secondary
        ),
      null => (
          Icons.hourglass_empty,
          'Leyendo la sesión…',
          scheme.onSurfaceVariant
        ),
    };
    final claude = widget.target.providerId == 'claude';
    return Material(
      color: scheme.surfaceContainerLow,
      child: Column(children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 8, 8, 8),
          child: Row(children: [
            Icon(icon, color: color, size: 20),
            const SizedBox(width: 8),
            Expanded(
                child: Text(text,
                    key: const Key('dev-state'),
                    style: theme.textTheme.titleSmall?.copyWith(color: color))),
            if (state == DevAgentState.working)
              TextButton(
                  key: const Key('dev-interrupt'),
                  onPressed: _session.acting ? null : _interrupt,
                  child: const Text('Detener')),
            if (claude)
              IconButton(
                  key: const Key('dev-toggle-view'),
                  tooltip: _showScreen ? 'Ver conversación' : 'Ver pantalla',
                  onPressed: () => setState(() => _showScreen = !_showScreen),
                  icon: Icon(_showScreen
                      ? Icons.chat_bubble_outline
                      : Icons.desktop_windows_outlined)),
          ]),
        ),
        if (state == DevAgentState.working)
          const LinearProgressIndicator(minHeight: 2),
      ]),
    );
  }

  Widget _content(ThemeData theme, DevObservation? observation) {
    if (observation == null) {
      return Center(
          child: _session.error == null
              ? const CircularProgressIndicator()
              : const SizedBox.shrink());
    }
    final dialog = observation.dialog;
    final children = <Widget>[
      if (_showScreen)
        _screenView(theme, observation.screen)
      else if (observation.entries.isEmpty)
        Padding(
          padding: const EdgeInsets.symmetric(vertical: 24),
          child: Text(
              'Todavía no hay conversación para mostrar. Escribile al agente '
              'abajo o mirá la pantalla.',
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
        )
      else
        for (final entry in observation.entries) _entry(theme, entry),
      if (dialog != null)
        _dialogCard(theme, dialog)
      else if (observation.state == DevAgentState.needsAnswer)
        Card(
          key: const Key('dev-question-unread'),
          child: ListTile(
            leading: const Icon(Icons.help_outline),
            title: const Text('El agente espera una respuesta'),
            subtitle: const Text('No pude leer sus opciones. Mirá la '
                'pantalla o respondé en la terminal.'),
            trailing: TextButton(
                onPressed: _openTerminal, child: const Text('Terminal')),
          ),
        ),
      _supervisor(theme),
    ];
    // Reversed, so the list starts at the bottom and follows new lines.
    return ListView(
      key: const Key('dev-feed'),
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 12, 12, 12),
      children: children.reversed.toList(),
    );
  }

  Widget _screenView(ThemeData theme, String screen) => Container(
        key: const Key('dev-screen'),
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: theme.colorScheme.surfaceContainerLowest,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: theme.colorScheme.outlineVariant),
        ),
        child: SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: SelectableText(screen.isEmpty ? ' ' : screen,
              style: devMonospace),
        ),
      );

  Widget _entry(ThemeData theme, DevFeedEntry entry) {
    final scheme = theme.colorScheme;
    final width = MediaQuery.sizeOf(context).width;
    Widget bubble(Color color, Alignment alignment, String label) => Align(
          alignment: alignment,
          child: Container(
            constraints: BoxConstraints(maxWidth: width * 0.86),
            margin: const EdgeInsets.symmetric(vertical: 4),
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
            decoration: BoxDecoration(
                color: color, borderRadius: BorderRadius.circular(14)),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(label,
                    style: theme.textTheme.labelSmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
                const SizedBox(height: 2),
                SelectableText(entry.text),
              ],
            ),
          ),
        );
    switch (entry.kind) {
      case DevFeedKind.owner:
        return bubble(
            scheme.primaryContainer, Alignment.centerRight, 'Pedido al agente');
      case DevFeedKind.agent:
        return bubble(scheme.surfaceContainerHigh, Alignment.centerLeft,
            widget.target.agentName);
      case DevFeedKind.tool:
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 2),
          child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.build_circle_outlined,
                size: 16, color: scheme.onSurfaceVariant),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                  entry.text.isEmpty
                      ? entry.title ?? 'Herramienta'
                      : '${entry.title ?? 'Herramienta'} · ${entry.text}',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: devMonospace.copyWith(color: scheme.onSurfaceVariant)),
            ),
          ]),
        );
      case DevFeedKind.result:
      case DevFeedKind.error:
        return Padding(
          padding: const EdgeInsets.only(left: 22, bottom: 2),
          child: Text(entry.text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: devMonospace.copyWith(
                  fontSize: 11,
                  color: entry.kind == DevFeedKind.error
                      ? scheme.error
                      : scheme.outline)),
        );
    }
  }

  Widget _dialogCard(ThemeData theme, AgentDialog dialog) {
    final scheme = theme.colorScheme;
    return Card(
      key: const Key('dev-dialog'),
      color: scheme.tertiaryContainer,
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.help_outline, color: scheme.onTertiaryContainer),
              const SizedBox(width: 8),
              Expanded(
                child: Text(dialog.question,
                    style: theme.textTheme.titleMedium?.copyWith(
                        color: scheme.onTertiaryContainer,
                        fontWeight: FontWeight.w600)),
              ),
            ]),
            if (dialog.context.isNotEmpty) ...[
              const SizedBox(height: 8),
              Container(
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: scheme.surfaceContainerLowest,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(dialog.context,
                    maxLines: 12,
                    overflow: TextOverflow.ellipsis,
                    style: devMonospace),
              ),
            ],
            const SizedBox(height: 10),
            for (var i = 0; i < dialog.options.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: FilledButton.tonal(
                  key: Key('dev-dialog-option-$i'),
                  style: FilledButton.styleFrom(
                    alignment: Alignment.centerLeft,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 14, vertical: 12),
                  ),
                  onPressed: _session.acting ? null : () => _answer(dialog, i),
                  child: Row(children: [
                    if (dialog.widensPermissions(i)) ...[
                      const Icon(Icons.warning_amber_rounded, size: 18),
                      const SizedBox(width: 8),
                    ],
                    Expanded(child: Text(dialog.options[i].label)),
                  ]),
                ),
              ),
            Text(
                'Se responde con las flechas y Enter, solo cuando tocás una '
                'opción.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: scheme.onTertiaryContainer)),
          ],
        ),
      ),
    );
  }

  Widget _supervisor(ThemeData theme) {
    final scheme = theme.colorScheme;
    final conversation = _session.conversation;
    final messages = conversation.messages;
    final last = messages.isEmpty ? null : messages.last;
    final reply = last?.role == CopilotRole.copilot ? last : null;
    final index = messages.length - 1;
    return Card(
      key: const Key('dev-supervisor'),
      margin: const EdgeInsets.only(top: 12),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(14, 8, 8, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.auto_awesome, color: scheme.primary, size: 20),
              const SizedBox(width: 8),
              Expanded(
                  child: Text('Copiloto', style: theme.textTheme.titleSmall)),
              Text('Automático', style: theme.textTheme.bodySmall),
              Switch(
                key: const Key('dev-auto'),
                value: _session.autoPropose,
                onChanged: (value) => _session.autoPropose = value,
              ),
            ]),
            if (conversation.busy) ...[
              const LinearProgressIndicator(minHeight: 2),
              const SizedBox(height: 8),
              const Text('Pensando opciones…'),
            ] else if (conversation.error != null) ...[
              Text(conversation.error!,
                  key: const Key('dev-supervisor-error'),
                  style: TextStyle(color: scheme.error)),
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton(
                    onPressed: () =>
                        conversation.retry(widget.copilot, widget.target),
                    child: const Text('Reintentar')),
              ),
            ] else if (reply == null)
              Padding(
                padding: const EdgeInsets.only(right: 6, bottom: 4),
                child: Text(
                    _session.autoPropose
                        ? 'Cuando el agente termine un turno te propongo cómo '
                            'seguir. Vos elegís qué se envía.'
                        : 'Tocá Proponer para pedirme opciones.',
                    style: theme.textTheme.bodyMedium
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              )
            else ...[
              Padding(
                padding: const EdgeInsets.only(right: 6),
                child: SelectableText(reply.text,
                    key: const Key('dev-supervisor-text')),
              ),
              for (var i = 0; i < reply.choices.length; i++)
                _option(theme, index, i, reply.choices[i]),
            ],
            if (!conversation.busy)
              Align(
                alignment: Alignment.centerRight,
                child: TextButton.icon(
                  key: const Key('dev-propose'),
                  onPressed: () => _session.propose(),
                  icon: const Icon(Icons.refresh, size: 18),
                  label: Text(reply == null ? 'Proponer' : 'Otras opciones'),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _option(ThemeData theme, int index, int option, CopilotOption choice) {
    final conversation = _session.conversation;
    final sent = conversation.wasSent(index, option);
    final sending = conversation.sending;
    return Container(
      margin: const EdgeInsets.only(top: 8, right: 6),
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 4),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHigh,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
              choice.title == null
                  ? 'Opción ${option + 1}'
                  : 'Opción ${option + 1} · ${choice.title}',
              style: theme.textTheme.labelLarge
                  ?.copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(choice.prompt,
              maxLines: 4,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodySmall),
          Row(mainAxisAlignment: MainAxisAlignment.end, children: [
            TextButton(
              key: Key('dev-edit-option-$option'),
              onPressed: sending
                  ? null
                  : () => _editOption(index, option, choice.prompt),
              child: const Text('Editar'),
            ),
            const SizedBox(width: 4),
            FilledButton.tonalIcon(
              key: Key('dev-send-option-$option'),
              onPressed: sent || sending
                  ? null
                  : () => _sendOption(index, option, choice.prompt),
              icon: Icon(sent ? Icons.check : Icons.send, size: 18),
              label: Text(sent ? 'Enviado' : 'Enviar'),
            ),
          ]),
        ],
      ),
    );
  }

  Widget _composer(ThemeData theme) => Material(
        color: theme.colorScheme.surfaceContainerLow,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(children: [
            Expanded(
              child: ChatReturn(
                onSend: _sendText,
                child: TextField(
                  key: const Key('dev-input'),
                  controller: _input,
                  minLines: 1,
                  maxLines: 4,
                  // Return sends: as a new line, the text never left the phone.
                  textInputAction: chatReturnAction,
                  keyboardType: TextInputType.multiline,
                  textCapitalization: TextCapitalization.sentences,
                  // Keeps the keyboard open.
                  onEditingComplete: () {},
                  onSubmitted: (_) => _sendText(),
                  decoration: const InputDecoration(
                    hintText: 'Escribile al agente o pedile ideas al copiloto',
                    isDense: true,
                  ),
                ),
              ),
            ),
            IconButton(
              key: const Key('dev-ask'),
              tooltip: 'Pedir opciones al copiloto',
              onPressed: _session.conversation.busy ? null : _ask,
              icon: const Icon(Icons.auto_awesome_outlined),
            ),
            IconButton.filled(
              key: const Key('dev-send'),
              tooltip: 'Enviar al agente',
              onPressed: _session.acting ? null : _sendText,
              icon: const Icon(Icons.send),
            ),
          ]),
        ),
      );
}
