import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../copilot/application/copilot_conversation.dart';
import '../../copilot/application/copilot_service.dart';
import '../../copilot/domain/copilot_models.dart';
import '../domain/development_models.dart';
import 'development_service.dart';

/// How often an open agent session is read while it is on screen.
const devPollInterval = Duration(milliseconds: 2500);

/// What the supervisor is asked when the agent finishes a turn.
const devAutoRequest = 'El agente terminó su turno. Resumí en dos o tres '
    'líneas qué hizo y si quedó algo pendiente, y proponé de una a tres '
    'opciones para el próximo pedido.';

/// What the supervisor is asked when the owner taps «Proponer».
const devManualRequest = 'Proponé de una a tres opciones para el próximo '
    'pedido al agente, según lo que hizo hasta ahora.';

/// One agent session open in the Desarrollo tab: reads it every
/// [interval] while it is on screen, asks the supervisor (the copilot, with
/// the owner's Claude subscription) for options when the agent finishes a
/// turn, and sends answers and prompts only when the owner taps them.
class DevelopmentSession extends ChangeNotifier {
  DevelopmentSession({
    required this.service,
    required this.copilot,
    required this.target,
    this.interval = devPollInterval,
  }) : conversation = CopilotConversation.forTarget(target) {
    conversation.addListener(_onConversation);
  }

  final DevelopmentService service;
  final CopilotService copilot;
  final CopilotTarget target;
  final Duration interval;

  /// The supervisor's exchange about this session, shared with the
  /// terminal's copilot panel.
  final CopilotConversation conversation;

  /// Last turn the supervisor was asked about, per session, so reopening a
  /// session does not ask again for the same turn.
  static final Map<String, String> _proposedTurns = {};
  static final Map<String, bool> _autoPropose = {};

  @visibleForTesting
  static void resetAll() {
    _proposedTurns.clear();
    _autoPropose.clear();
  }

  String get _key => '${target.serverId}/${target.sessionName}';

  DevObservation? _observation;
  String? _error;
  bool _reading = false;
  bool _acting = false;
  bool _disposed = false;
  Timer? _timer;

  DevObservation? get observation => _observation;
  String? get error => _error;

  /// An answer, prompt or stop is being sent.
  bool get acting => _acting;

  /// Whether the supervisor proposes options on its own when the agent
  /// finishes a turn. On by default for Claude Code, whose turns can be
  /// told apart; the owner still taps to send any option.
  bool get autoPropose => _autoPropose[_key] ?? target.providerId == 'claude';

  set autoPropose(bool value) {
    _autoPropose[_key] = value;
    notifyListeners();
    if (value) _maybePropose();
  }

  /// Starts reading the session every [interval].
  void start() {
    if (_disposed) return;
    _timer ??= Timer.periodic(interval, (_) => unawaited(refresh()));
    unawaited(refresh());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
  }

  bool get running => _timer != null;

  Future<void> refresh() async {
    if (_reading || _disposed) return;
    _reading = true;
    try {
      final observation = await service.observe(target);
      if (_disposed) return;
      _observation = observation;
      _error = null;
      _maybePropose();
    } on DevFailure catch (failure) {
      if (!_disposed) _error = devFailureMessage(failure.kind);
    } catch (_) {
      if (!_disposed) _error = devFailureMessage(DevFailureKind.badReply);
    } finally {
      _reading = false;
      if (!_disposed) notifyListeners();
    }
  }

  void _maybePropose() {
    final observation = _observation;
    if (!autoPropose || observation == null || !observation.agentFinishedTurn) {
      return;
    }
    final turn = observation.turnKey;
    if (turn == null || _proposedTurns[_key] == turn || conversation.busy) {
      return;
    }
    // Marked before asking, so a failed request is not repeated on its own.
    _proposedTurns[_key] = turn;
    unawaited(conversation.ask(copilot, target, devAutoRequest));
  }

  /// Asks the supervisor now, with the owner's [request] or for options.
  Future<void> propose([String? request]) {
    final turn = _observation?.turnKey;
    if (turn != null) _proposedTurns[_key] = turn;
    final text = request?.trim() ?? '';
    return conversation.ask(
        copilot, target, text.isEmpty ? devManualRequest : text);
  }

  /// Answers the agent's question with option [option]. Returns null on
  /// success, or the message to show.
  Future<String?> answer(int option) {
    final dialog = _observation?.dialog;
    if (dialog == null) {
      return Future.value(devFailureMessage(DevFailureKind.dialogChanged));
    }
    return _act(() => service.answerDialog(target, dialog, option));
  }

  /// Stops the agent's current work (Escape).
  Future<String?> interrupt() => _act(() => service.interrupt(target));

  /// Pastes [text] into the agent and presses Enter, refused while the agent
  /// works or shows a question (see [CopilotService.sendToAgent]).
  Future<String?> sendPrompt(String text) =>
      _act(() => copilot.sendToAgent(target, text));

  /// Sends option [option] of the supervisor's message [index].
  Future<String?> sendOption(int index, int option, String prompt) async {
    final result =
        await conversation.send(copilot, target, index, prompt, option: option);
    if (result == null) unawaited(refresh());
    return result == null ? null : _forDevelopment(result);
  }

  Future<String?> _act(Future<void> Function() action) async {
    if (_acting) return null;
    _acting = true;
    notifyListeners();
    try {
      await action();
      return null;
    } on DevFailure catch (failure) {
      return devFailureMessage(failure.kind);
    } on CopilotFailure catch (failure) {
      return _forDevelopment(copilotFailureMessage(failure),
          kind: failure.kind);
    } catch (_) {
      return devFailureMessage(DevFailureKind.sendFailed);
    } finally {
      _acting = false;
      if (!_disposed) {
        notifyListeners();
        unawaited(refresh());
      }
    }
  }

  /// In Desarrollo a pending question is answered with its buttons.
  String _forDevelopment(String message, {CopilotFailureKind? kind}) {
    if (kind == CopilotFailureKind.awaitingApproval ||
        message ==
            copilotFailureMessage(
                const CopilotFailure(CopilotFailureKind.awaitingApproval))) {
      return 'El agente está esperando que respondas su pregunta. Usá sus '
          'botones o la terminal, y después enviá el pedido.';
    }
    return message;
  }

  void _onConversation() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    stop();
    conversation.removeListener(_onConversation);
    super.dispose();
  }
}
