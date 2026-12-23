/// The agent session the copilot reads from and writes to.
class CopilotTarget {
  const CopilotTarget({
    required this.serverId,
    required this.sessionName,
    required this.workingDirectory,
    required this.agentName,
    this.providerId,
  });

  final String serverId;

  /// tmux session that runs the agent.
  final String sessionName;
  final String workingDirectory;

  /// Name shown to the owner, such as "Claude Code".
  final String agentName;

  /// Agent provider id; `claude` enables reading Claude Code's transcript.
  final String? providerId;

  /// Last folder of [workingDirectory], used as the project label.
  String get projectLabel {
    final parts = workingDirectory.split('/').where((part) => part.isNotEmpty);
    return parts.isEmpty ? workingDirectory : parts.last;
  }
}

enum CopilotRole { owner, copilot }

/// One prompt the copilot proposes, with an optional short title.
class CopilotOption {
  const CopilotOption(this.prompt, {this.title});
  final String prompt;
  final String? title;
}

class CopilotMessage {
  const CopilotMessage(this.role, this.text,
      {this.prompt, this.options = const []});

  final CopilotRole role;
  final String text;

  /// First prompt the copilot proposes for the agent, if any. Prompts are
  /// sent only when the owner taps send.
  final String? prompt;

  /// Every proposed prompt (up to three), best first.
  final List<CopilotOption> options;

  /// [options] when present, else [prompt] as the only choice.
  List<CopilotOption> get choices => options.isNotEmpty
      ? options
      : prompt == null
          ? const []
          : [CopilotOption(prompt!)];
}

enum CopilotFailureKind {
  disconnected,
  invalidTarget,
  captureFailed,
  missingFolder,
  notInstalled,
  notSignedIn,
  usageLimit,
  timeout,
  badReply,
  emptyRequest,
  tooLong,
  sendFailed,

  /// The agent shows a confirmation or option prompt. The copilot never
  /// answers it: the owner does, in the terminal or with a tap on
  /// Desarrollo's buttons (ADR-028).
  awaitingApproval,

  /// The agent is working, so a confirmation could appear before the Enter.
  agentBusy,
}

class CopilotFailure implements Exception {
  const CopilotFailure(this.kind, [this.detail]);

  final CopilotFailureKind kind;

  /// Short text from Claude Code or the server, shown after the message.
  final String? detail;

  @override
  String toString() => 'CopilotFailure(${kind.name})';
}

/// Message for the owner, in Spanish.
String copilotFailureMessage(CopilotFailure failure) {
  final base = switch (failure.kind) {
    CopilotFailureKind.disconnected =>
      'No hay conexión con el servidor. Conectate y probá de nuevo.',
    CopilotFailureKind.invalidTarget =>
      'La sesión del agente o la carpeta del proyecto no son válidas.',
    CopilotFailureKind.captureFailed =>
      'No pude leer la pantalla del agente. ¿Sigue abierta su sesión de tmux?',
    CopilotFailureKind.missingFolder =>
      'No encontré la carpeta del proyecto en el servidor.',
    CopilotFailureKind.notInstalled =>
      'Claude Code no está instalado en el servidor o no está en el PATH.',
    CopilotFailureKind.notSignedIn =>
      'Claude Code no tiene sesión iniciada en el servidor. Abrí una terminal, '
          'ejecutá claude e iniciá sesión.',
    CopilotFailureKind.usageLimit =>
      'Llegaste al límite de uso de tu suscripción de Claude. Probá más tarde.',
    CopilotFailureKind.timeout =>
      'Claude tardó demasiado en responder. Probá de nuevo.',
    CopilotFailureKind.badReply =>
      'Claude Code respondió algo que no esperaba.',
    CopilotFailureKind.emptyRequest => 'Escribí qué querés lograr.',
    CopilotFailureKind.tooLong => 'El texto es demasiado largo.',
    CopilotFailureKind.sendFailed =>
      'No pude enviar el prompt al agente. ¿Sigue abierta su sesión de tmux?',
    CopilotFailureKind.awaitingApproval =>
      'Parece que el agente espera una confirmación o que elijas una opción. '
          'Respondé en la terminal o con los botones de Desarrollo: el '
          'copiloto no contesta confirmaciones. '
          'Si no es así, copiá el prompt y pegalo vos.',
    CopilotFailureKind.agentBusy =>
      'El agente está trabajando. Esperá a que termine para enviar el prompt, '
          'o copialo y pegalo vos en la terminal.',
  };
  final detail = failure.detail;
  return detail == null || detail.isEmpty ? base : '$base ($detail)';
}
