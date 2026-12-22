import 'package:flutter/material.dart';

import '../../shared/scroll_behavior.dart';
import '../connections/application/ssh_connection_service.dart';
import '../connections/domain/ssh_models.dart' show SshFailure;
import 'assistant_protocol.dart';
import 'assistant_sessions.dart';

class AssistantPage extends StatefulWidget {
  const AssistantPage({super.key, required this.connection, this.sessions});
  final SshConnectionService? connection;

  /// In-memory conversations by server profile. When null, the conversation
  /// lives only as long as this page.
  final AssistantSessions? sessions;

  @override
  State<AssistantPage> createState() => _AssistantPageState();
}

class _AssistantPageState extends State<AssistantPage> {
  final _input = TextEditingController();
  final _transcript = ScrollController();
  late final String? _profileId;

  /// Conversation of [_profileId]: restored when the assistant is reopened
  /// on the same server profile, separate for every other profile.
  AssistantConversation? _conversation;
  List<AssistantTurn> get _messages => _conversation?.turns ?? const [];
  bool _sending = false;
  String? _error;

  /// Informational note about the last request (omitted history).
  String? _notice;

  @override
  void initState() {
    super.initState();
    _profileId = widget.connection?.connectedProfileId;
    final profileId = _profileId;
    if (profileId != null) {
      final conversation =
          (widget.sessions ?? AssistantSessions()).forProfile(profileId);
      _conversation = conversation;
      _input.text = conversation.draft;
      _input.addListener(() => conversation.draft = _input.text);
    }
  }

  /// Clears the history and the draft of the current profile only.
  void _newConversation() {
    _conversation?.clear();
    _input.clear();
    setState(() {
      _error = null;
      _notice = null;
    });
  }

  @override
  void dispose() {
    _transcript.dispose();
    _input.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final connection = widget.connection;
    final profileId = _profileId;
    final conversation = _conversation;
    final content = _input.text.trim();
    if (_sending ||
        content.isEmpty ||
        connection == null ||
        profileId == null ||
        conversation == null) {
      return;
    }
    final AssistantRequest request;
    try {
      request = buildAssistantRequest(conversation.turns, content);
    } on AssistantLimitExceeded catch (limit) {
      // Warn before sending: nothing reaches the server or OpenAI.
      setState(() {
        _error = limit.message;
        _notice = null;
      });
      return;
    }
    setState(() {
      _sending = true;
      _error = null;
      _notice = request.omittedExchanges == 0
          ? null
          : request.omittedExchanges == 1
              ? 'Se omitió el intercambio más antiguo para respetar el límite '
                  'de tamaño; OpenAI no lo verá.'
              : 'Se omitieron los ${request.omittedExchanges} intercambios más '
                  'antiguos para respetar el límite de tamaño; OpenAI no los '
                  'verá.';
    });
    // Exactly one attempt per tap: a failure is never retried automatically,
    // so it cannot cause a second charge. The draft stays until a reply.
    try {
      final result = await connection.runAssistant(profileId, request.payload);
      switch (interpretAssistantResult(result)) {
        case AssistantFailure(:final message):
          if (mounted) setState(() => _error = message);
        case AssistantReply(:final text, :final partialReason):
          // Kept even if the user left the page while waiting.
          conversation.turns
            ..add(AssistantTurn.user(content))
            ..add(AssistantTurn.assistant(text, partialReason: partialReason));
          if (!mounted) {
            if (conversation.draft.trim() == content) conversation.draft = '';
            return;
          }
          _input.clear();
          setState(() {});
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (!mounted || !_transcript.hasClients) return;
            _transcript.jumpTo(_transcript.position.maxScrollExtent);
          });
      }
    } on SshFailure catch (failure) {
      if (mounted) setState(() => _error = assistantSshFailureMessage(failure));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Asistente OpenAI'),
        actions: [
          IconButton(
            tooltip: 'Nueva conversación',
            onPressed: _sending || (_conversation?.isEmpty ?? true)
                ? null
                : _newConversation,
            icon: const Icon(Icons.add_comment_outlined),
          ),
        ],
      ),
      body: SafeArea(
        child: _profileId == null
            ? const Padding(
                padding: EdgeInsets.all(20),
                child: Text(
                  'Primero conectá un servidor en Servers y volvé a abrir el asistente. '
                  'La primera vez, configurá la clave desde la terminal Linux con '
                  'agentdeck-ai configure.',
                ),
              )
            : Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(
                    child: TextSelectionScrollConfiguration(
                        child: ListView(
                      controller: _transcript,
                      padding: const EdgeInsets.all(16),
                      children: [
                        const Text(
                          'Los mensajes que envíes se comparten con OpenAI. '
                          'Pegá solo el código o el error que quieras consultar. '
                          'La conversación y el borrador de este servidor '
                          'se guardan solo en memoria hasta que cierres la app '
                          'o toques Nueva conversación.',
                        ),
                        for (final message in _messages)
                          Card(
                            child: Padding(
                              padding: const EdgeInsets.all(14),
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                      message.role == 'user' ? 'Vos' : 'OpenAI',
                                      style: Theme.of(context)
                                          .textTheme
                                          .labelLarge),
                                  const SizedBox(height: 6),
                                  SelectableText(message.content),
                                  if (message.partialReason
                                      case final reason?) ...[
                                    const SizedBox(height: 8),
                                    Text(
                                      assistantPartialLabel(reason),
                                      key: const Key('assistant-partial'),
                                      style: TextStyle(
                                          fontStyle: FontStyle.italic,
                                          color: Theme.of(context)
                                              .colorScheme
                                              .tertiary),
                                    ),
                                  ],
                                ],
                              ),
                            ),
                          ),
                      ],
                    )),
                  ),
                  if (_sending) const LinearProgressIndicator(),
                  if (_notice case final notice?)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(notice,
                          key: const Key('assistant-notice'),
                          style: Theme.of(context).textTheme.bodySmall),
                    ),
                  if (_error case final error?)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: Text(error,
                          key: const Key('assistant-error'),
                          style: TextStyle(
                              color: Theme.of(context).colorScheme.error)),
                    ),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _input,
                            enabled: !_sending,
                            maxLines: 4,
                            minLines: 1,
                            // No maxLength: it would cut pasted text silently
                            // and counts graphemes, not the server's limit.
                            onChanged: (_) => setState(() {}),
                            decoration: InputDecoration(
                              labelText: 'Consulta',
                              hintText: '¿Qué significa este error?',
                              border: const OutlineInputBorder(),
                              counterText: '${_input.text.trim().runes.length}'
                                  '/$assistantMaxUserChars',
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        IconButton.filled(
                          tooltip: 'Enviar a OpenAI',
                          onPressed: _sending ? null : _send,
                          icon: const Icon(Icons.send),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}
