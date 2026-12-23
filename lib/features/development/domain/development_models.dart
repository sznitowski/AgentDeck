import '../../copilot/application/copilot_service.dart';
import '../../copilot/domain/copilot_models.dart';
import 'agent_dialog.dart';

/// An agent session found on the connected server: an AgentDeck agent tmux
/// session (`ad_agent_*`), launched from any device, or an AgentDeck shell
/// (`ad_*`) where Claude Code is running.
class DevSessionInfo {
  const DevSessionInfo({
    required this.name,
    required this.path,
    required this.providerId,
    this.activityAt,
    this.attachedClients = 0,
    this.claudeStatus,
  });

  /// tmux session name.
  final String name;

  /// Folder the agent works in: Claude Code's working folder when known,
  /// else the folder the tmux session started in.
  final String path;

  /// Provider id taken from the session name (`ad_agent_<provider>_…`), or
  /// `claude` for a shell where Claude Code runs.
  final String providerId;
  final DateTime? activityAt;
  final int attachedClients;

  /// What Claude Code reports for the session (`idle` or `busy`), if it runs
  /// there.
  final String? claudeStatus;

  bool get runsClaude => claudeStatus != null;
}

enum DevFeedKind { owner, agent, tool, result, error }

/// One line of the agent's conversation, read from Claude Code's transcript.
class DevFeedEntry {
  const DevFeedEntry(this.kind, this.text, {this.title});
  final DevFeedKind kind;
  final String text;

  /// Tool name for [DevFeedKind.tool].
  final String? title;
}

enum DevAgentState {
  /// The agent is working on a request.
  working,

  /// The agent shows a confirmation or a choice.
  needsAnswer,

  /// The agent waits for the next request.
  ready,
}

/// What the agent's session looks like now.
class DevObservation {
  const DevObservation({
    required this.screen,
    this.claudeStatus,
    this.entries = const [],
    this.turnKey,
    this.dialog,
  });

  /// Text of the agent's tmux pane, with some scrollback.
  final String screen;

  /// Claude Code's `status` for the session (`idle`, `busy`), if it runs.
  final String? claudeStatus;

  /// Recent conversation, oldest first (Claude Code only).
  final List<DevFeedEntry> entries;

  /// Identifies the latest transcript message; it changes whenever the
  /// conversation moves.
  final String? turnKey;

  /// Confirmation or choice the agent shows, when it could be read.
  final AgentDialog? dialog;

  DevAgentState get state {
    if (dialog != null) return DevAgentState.needsAnswer;
    final block = agentInputBlock(screen);
    if (block == CopilotFailureKind.awaitingApproval) {
      return DevAgentState.needsAnswer;
    }
    if (claudeStatus == 'busy' || block == CopilotFailureKind.agentBusy) {
      return DevAgentState.working;
    }
    return DevAgentState.ready;
  }

  /// Whether Claude Code has finished a turn and waits for the next request:
  /// it reports `idle`, shows no prompt, and the agent spoke last.
  bool get agentFinishedTurn =>
      claudeStatus == 'idle' &&
      state == DevAgentState.ready &&
      entries.isNotEmpty &&
      entries.last.kind == DevFeedKind.agent;
}

enum DevFailureKind {
  disconnected,
  noPython,
  sessionGone,
  badReply,

  /// The agent's question changed before the answer was sent.
  dialogChanged,

  /// The selection did not land on the chosen option, so Enter was not sent.
  selectFailed,
  sendFailed,

  /// Stop applies only while the agent works and shows no question.
  notWorking,
}

class DevFailure implements Exception {
  const DevFailure(this.kind);
  final DevFailureKind kind;

  @override
  String toString() => 'DevFailure(${kind.name})';
}

/// Message for the owner, in Spanish.
String devFailureMessage(DevFailureKind kind) => switch (kind) {
      DevFailureKind.disconnected =>
        'No hay conexión con el servidor. Conectate y probá de nuevo.',
      DevFailureKind.noPython =>
        'El servidor necesita python3 para mostrar los agentes.',
      DevFailureKind.sessionGone =>
        'La sesión del agente ya no existe en el servidor.',
      DevFailureKind.badReply =>
        'El servidor respondió algo que no esperaba. Probá de nuevo.',
      DevFailureKind.dialogChanged =>
        'La pregunta del agente cambió antes de responder. Revisá la nueva y '
            'elegí otra vez.',
      DevFailureKind.selectFailed =>
        'No pude marcar esa opción, así que no confirmé nada. Probá de nuevo '
            'o respondé en la terminal.',
      DevFailureKind.sendFailed =>
        'No pude enviar la tecla al agente. ¿Sigue abierta su sesión de tmux?',
      DevFailureKind.notWorking =>
        'El agente no está trabajando o está esperando una respuesta.',
    };
