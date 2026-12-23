import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../application/copilot_conversation.dart';
import '../application/copilot_service.dart';
import '../domain/copilot_models.dart';

/// Quick requests shown before the first message.
const copilotSuggestions = <(String, String)>[
  (
    'Resumime qué hizo',
    'Resumime qué hizo el agente hasta ahora y en qué estado quedó.'
  ),
  ('Próximo paso', 'Proponé el próximo paso y armame el prompt.'),
  (
    '¿Algo falló?',
    'Revisá si hay errores, tests que fallan o algo pendiente, y proponé '
        'cómo seguir.'
  ),
  (
    'Pedir tests',
    'Armame un prompt para que el agente agregue o corra los tests de lo '
        'último que hizo.'
  ),
];

/// Full-screen copilot, for phones and narrow windows.
class CopilotPage extends StatelessWidget {
  const CopilotPage({super.key, required this.target, required this.service});

  final CopilotTarget target;
  final CopilotService service;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('Copiloto · ${target.projectLabel}')),
        body: SafeArea(
            child:
                CopilotPanel(target: target, service: service, header: false)),
      );
}

/// Chat with the copilot about one agent session. Proposed prompts reach the
/// agent only when the owner taps send.
class CopilotPanel extends StatefulWidget {
  const CopilotPanel({
    super.key,
    required this.target,
    required this.service,
    this.onClose,
    this.header = true,
  });

  final CopilotTarget target;
  final CopilotService service;

  /// Shows a close button in the header (side panel).
  final VoidCallback? onClose;

  /// Whether to show the panel's own title row.
  final bool header;

  @override
  State<CopilotPanel> createState() => _CopilotPanelState();
}

class _CopilotPanelState extends State<CopilotPanel> {
  final _input = TextEditingController();
  final _scroll = ScrollController();
  late CopilotConversation _conversation;

  @override
  void initState() {
    super.initState();
    _conversation = CopilotConversation.forTarget(widget.target)
      ..addListener(_changed);
  }

  @override
  void didUpdateWidget(CopilotPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    final next = CopilotConversation.forTarget(widget.target);
    if (!identical(next, _conversation)) {
      _conversation.removeListener(_changed);
      _conversation = next..addListener(_changed);
    }
  }

  @override
  void dispose() {
    _conversation.removeListener(_changed);
    _input.dispose();
    _scroll.dispose();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    setState(() {});
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.animateTo(_scroll.position.maxScrollExtent,
            duration: const Duration(milliseconds: 200), curve: Curves.easeOut);
      }
    });
  }

  void _submit([String? preset]) {
    final text = preset ?? _input.text;
    if (text.trim().isEmpty || _conversation.busy) return;
    if (preset == null) _input.clear();
    unawaited(_conversation.ask(widget.service, widget.target, text));
  }

  Future<void> _send(int index, String prompt, [int option = 0]) async {
    final error = await _conversation
        .send(widget.service, widget.target, index, prompt, option: option);
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(SnackBar(
        content: Text(error ?? 'Enviado a ${widget.target.agentName}')));
  }

  Future<void> _edit(int index, String prompt, [int option = 0]) async {
    final edited = await showDialog<String>(
      context: context,
      builder: (context) => EditPromptDialog(prompt: prompt),
    );
    if (edited != null && edited.trim().isNotEmpty) {
      await _send(index, edited, option);
    }
  }

  Future<void> _copy(String prompt) async {
    await Clipboard.setData(ClipboardData(text: prompt));
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
        ?.showSnackBar(const SnackBar(content: Text('Prompt copiado')));
  }

  KeyEventResult _inputKey(FocusNode node, KeyEvent event) {
    // On a computer keyboard Enter sends and Shift+Enter adds a line.
    if (event is KeyDownEvent &&
        (event.logicalKey == LogicalKeyboardKey.enter ||
            event.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        !HardwareKeyboard.instance.isShiftPressed) {
      _submit();
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final messages = _conversation.messages;
    return Material(
      color: scheme.surface,
      child: Column(children: [
        if (widget.header) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 8, 8),
            child: Row(children: [
              Icon(Icons.auto_awesome, color: scheme.primary),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('Copiloto',
                        style: Theme.of(context).textTheme.titleMedium),
                    Text(
                        '${widget.target.agentName} · '
                        '${widget.target.projectLabel}',
                        style: TextStyle(
                            fontSize: 12, color: scheme.onSurfaceVariant)),
                  ],
                ),
              ),
              IconButton(
                  tooltip: 'Nueva conversación',
                  onPressed: _conversation.busy || messages.isEmpty
                      ? null
                      : _conversation.clear,
                  icon: const Icon(Icons.restart_alt)),
              if (widget.onClose != null)
                IconButton(
                    key: const Key('copilot-close'),
                    tooltip: 'Cerrar copiloto',
                    onPressed: widget.onClose,
                    icon: const Icon(Icons.close)),
            ]),
          ),
          const Divider(height: 1),
        ],
        Expanded(
          child: messages.isEmpty && !_conversation.busy
              ? _intro(scheme)
              : ListView(
                  controller: _scroll,
                  padding: const EdgeInsets.all(12),
                  children: [
                    for (var i = 0; i < messages.length; i++)
                      _bubble(i, messages[i], scheme),
                    if (_conversation.busy) _thinking(scheme),
                    if (_conversation.error != null) _failure(scheme),
                  ],
                ),
        ),
        const Divider(height: 1),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
          child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
            Expanded(
              child: Focus(
                onKeyEvent: _inputKey,
                child: TextField(
                  key: const Key('copilot-input'),
                  controller: _input,
                  minLines: 1,
                  maxLines: 5,
                  maxLength: copilotMaxRequestChars,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                    hintText: 'Contale al copiloto qué querés lograr…',
                    counterText: '',
                    isDense: true,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              key: const Key('copilot-send'),
              tooltip: 'Preguntar al copiloto',
              onPressed: _conversation.busy ? null : () => _submit(),
              icon: const Icon(Icons.arrow_upward),
            ),
          ]),
        ),
      ]),
    );
  }

  Widget _intro(ColorScheme scheme) => ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Contale qué querés lograr. El copiloto lee la conversación y la '
            'pantalla de ${widget.target.agentName} y te propone el próximo '
            'prompt; vos decidís si se lo enviás.',
            style: const TextStyle(height: 1.4),
          ),
          const SizedBox(height: 16),
          Wrap(spacing: 8, runSpacing: 8, children: [
            for (final (label, request) in copilotSuggestions)
              ActionChip(
                avatar: const Icon(Icons.bolt, size: 16),
                label: Text(label),
                onPressed: () => _submit(request),
              ),
          ]),
          const SizedBox(height: 20),
          Text(
            'Usa tu suscripción de Claude en el servidor (modelo Sonnet). '
            'Revisá cada prompt antes de enviarlo: el agente puede ejecutar '
            'comandos en el servidor.',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          ),
        ],
      );

  Widget _thinking(ColorScheme scheme) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Text('Leyendo a ${widget.target.agentName} y pensando…',
                style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant)),
          ],
        ),
      );

  Widget _failure(ColorScheme scheme) => Container(
        key: const Key('copilot-error'),
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: scheme.errorContainer,
          borderRadius: BorderRadius.circular(12),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(_conversation.error!,
                style: TextStyle(color: scheme.onErrorContainer)),
            Align(
              alignment: Alignment.centerRight,
              child: TextButton(
                onPressed: () => unawaited(
                    _conversation.retry(widget.service, widget.target)),
                child: const Text('Reintentar'),
              ),
            ),
          ],
        ),
      );

  Widget _bubble(int index, CopilotMessage message, ColorScheme scheme) {
    final owner = message.role == CopilotRole.owner;
    final choices = message.choices;
    return Align(
      alignment: owner ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 620),
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 6),
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color:
                owner ? scheme.primaryContainer : scheme.surfaceContainerHigh,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(message.text,
                  style: TextStyle(
                      height: 1.4,
                      color: owner
                          ? scheme.onPrimaryContainer
                          : scheme.onSurface)),
              for (var j = 0; j < choices.length; j++) ...[
                const SizedBox(height: 10),
                _promptCard(index, j, choices[j],
                    choices.length > 1 ? 'Opción ${j + 1}' : null, scheme),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _promptCard(int index, int option, CopilotOption choice, String? label,
      ColorScheme scheme) {
    final prompt = choice.prompt;
    final suffix = option == 0 ? '$index' : '$index-$option';
    final sent = _conversation.wasSent(index, option);
    final sending = _conversation.sending;
    final heading = [
      label ?? 'Prompt propuesto',
      if (choice.title != null) choice.title!,
    ].join(' · ');
    return Container(
      key: Key('copilot-prompt-$suffix'),
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: scheme.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: scheme.primary.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(heading,
              style: TextStyle(
                  fontSize: 11,
                  fontWeight: FontWeight.w600,
                  letterSpacing: 0.4,
                  color: scheme.primary)),
          const SizedBox(height: 6),
          SelectableText(prompt, style: const TextStyle(height: 1.4)),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 4, children: [
            FilledButton.icon(
              key: Key('copilot-send-prompt-$suffix'),
              onPressed: sending ? null : () => _send(index, prompt, option),
              icon: Icon(sent ? Icons.check : Icons.send, size: 18),
              label: Text(sent ? 'Enviado · reenviar' : 'Enviar al agente'),
            ),
            OutlinedButton.icon(
              key: Key('copilot-edit-prompt-$suffix'),
              onPressed: sending ? null : () => _edit(index, prompt, option),
              icon: const Icon(Icons.edit, size: 18),
              label: const Text('Editar y enviar'),
            ),
            TextButton.icon(
              key: Key('copilot-copy-prompt-$suffix'),
              onPressed: () => _copy(prompt),
              icon: const Icon(Icons.copy, size: 18),
              label: const Text('Copiar'),
            ),
          ]),
        ],
      ),
    );
  }
}

/// Edits a proposed prompt before it is sent (copilot panel and Desarrollo).
/// The dialog owns its controller so the text field outlives the close
/// animation.
class EditPromptDialog extends StatefulWidget {
  const EditPromptDialog({super.key, required this.prompt});

  final String prompt;

  @override
  State<EditPromptDialog> createState() => _EditPromptDialogState();
}

class _EditPromptDialogState extends State<EditPromptDialog> {
  late final _controller = TextEditingController(text: widget.prompt);

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Editar prompt'),
        content: SizedBox(
          width: 560,
          child: TextField(
            key: const Key('copilot-edit-field'),
            controller: _controller,
            minLines: 6,
            maxLines: 16,
            autofocus: true,
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancelar')),
          FilledButton.icon(
              key: const Key('copilot-edit-send'),
              onPressed: () => Navigator.pop(context, _controller.text),
              icon: const Icon(Icons.send),
              label: const Text('Enviar al agente')),
        ],
      );
}
