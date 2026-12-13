import 'dart:convert';

import '../connections/domain/ssh_models.dart';

/// Limits shared with `server/agentdeck-ai` (keep both in sync).
const assistantMaxRequestBytes = 48000; // stdin line, newline included
const assistantMaxUserChars = 3000; // code points, as Python's len()
const assistantMaxAssistantChars = 24000; // earlier replies sent as history
const assistantMaxHistoryExchanges = 3; // the server accepts 1, 3, 5 or 7

class AssistantTurn {
  const AssistantTurn.user(this.content)
      : role = 'user',
        partialReason = null;
  const AssistantTurn.assistant(this.content, {this.partialReason})
      : role = 'assistant';

  final String role;
  final String content;

  /// Set when OpenAI cut the reply short (`max_output_tokens`,
  /// `content_filter` or `other`).
  final String? partialReason;

  Map<String, String> toJson() => {'role': role, 'content': content};
}

/// The message cannot be sent; nothing reached the server.
class AssistantLimitExceeded implements Exception {
  const AssistantLimitExceeded(this.message);
  final String message;
  @override
  String toString() => message;
}

class AssistantRequest {
  const AssistantRequest(this.payload, this.omittedExchanges);

  /// One JSON line (without the newline) for `agentdeck-ai chat`.
  final String payload;

  /// Earlier exchanges left out to respect the limits.
  final int omittedExchanges;
}

int _lineBytes(List<Map<String, String>> messages) =>
    utf8.encode(jsonEncode(messages)).length + 1;

/// Builds the request for [message], always including it, plus as many of the
/// most recent complete exchanges of [history] as fit. Throws
/// [AssistantLimitExceeded] when [message] alone is over a limit.
AssistantRequest buildAssistantRequest(
    List<AssistantTurn> history, String message) {
  final chars = message.runes.length;
  if (chars > assistantMaxUserChars) {
    throw AssistantLimitExceeded(
        'Tu mensaje tiene $chars caracteres y el límite es '
        '$assistantMaxUserChars. Acortalo o dividilo antes de enviarlo; '
        'no se envió nada.');
  }
  final current = AssistantTurn.user(message).toJson();
  if (_lineBytes([current]) > assistantMaxRequestBytes) {
    throw const AssistantLimitExceeded(
        'Tu mensaje supera el tamaño máximo de una consulta. Acortalo antes '
        'de enviarlo; no se envió nada.');
  }

  final exchanges = <List<Map<String, String>>>[];
  for (var i = 0; i + 1 < history.length; i += 2) {
    final user = history[i], reply = history[i + 1];
    if (user.role != 'user' || reply.role != 'assistant') continue;
    exchanges.add([user.toJson(), reply.toJson()]);
  }

  // Newest first; stop at the first exchange that does not fit so the
  // conversation sent stays contiguous.
  final kept = <Map<String, String>>[];
  var included = 0;
  for (final exchange in exchanges.reversed) {
    if (included == assistantMaxHistoryExchanges ||
        exchange[1]['content']!.runes.length > assistantMaxAssistantChars ||
        exchange[0]['content']!.runes.length > assistantMaxUserChars) {
      break;
    }
    final candidate = [...exchange, ...kept];
    if (_lineBytes([...candidate, current]) > assistantMaxRequestBytes) break;
    kept
      ..clear()
      ..addAll(candidate);
    included++;
  }
  return AssistantRequest(
      jsonEncode([...kept, current]), exchanges.length - included);
}

sealed class AssistantOutcome {
  const AssistantOutcome();
}

class AssistantReply extends AssistantOutcome {
  const AssistantReply(this.text, {this.partialReason});
  final String text;
  final String? partialReason;
}

class AssistantFailure extends AssistantOutcome {
  const AssistantFailure(this.message);
  final String message;
}

String assistantPartialLabel(String reason) => switch (reason) {
      'max_output_tokens' =>
        'Respuesta parcial: OpenAI alcanzó el límite de longitud. Pedí que '
            'continúe o una respuesta más corta.',
      'content_filter' =>
        'Respuesta parcial: el filtro de contenido de OpenAI la interrumpió.',
      _ => 'Respuesta parcial: OpenAI la terminó antes de tiempo.',
    };

String _incompleteMessage(Object? reason) => switch (reason) {
      'max_output_tokens' =>
        'OpenAI alcanzó el límite de longitud antes de escribir texto. '
            'Pedí algo más acotado.',
      'content_filter' =>
        'OpenAI no devolvió texto porque su filtro de contenido bloqueó la '
            'respuesta. Reformulá la consulta.',
      _ => 'OpenAI terminó la respuesta antes de tiempo y sin texto. '
          'Podés reenviar la consulta.',
    };

String _errorMessage(Object? code, Object? reason) => switch (code) {
      'credential' => 'El servidor no tiene una clave de OpenAI utilizable. '
          'En la terminal del servidor ejecutá agentdeck-ai configure.',
      'unauthorized' => 'OpenAI rechazó la clave. Creá una clave nueva en tu '
          'proyecto de OpenAI y volvé a ejecutar agentdeck-ai configure en el '
          'servidor.',
      'forbidden' => 'La clave no tiene permiso para esta consulta. Revisá en '
          'OpenAI los permisos de la clave y del proyecto (acceso a Responses).',
      'model' => 'El modelo que usa agentdeck-ai no está disponible para tu '
          'proyecto de OpenAI. Revisá el acceso a modelos del proyecto o '
          'actualizá agentdeck-ai en el servidor.',
      'quota' => 'Tu proyecto de OpenAI no tiene saldo o cuota disponible. '
          'Revisá la facturación antes de volver a enviar.',
      'rate_limited' => 'OpenAI recibió demasiadas solicitudes. Esperá un '
          'minuto y volvé a enviar.',
      'timeout' => 'OpenAI no respondió a tiempo. No se reenvió '
          'automáticamente; OpenAI pudo haberla procesado. Tu mensaje quedó en '
          'el campo por si querés reenviarlo.',
      'network' => 'El servidor no pudo conectarse con OpenAI. Revisá su '
          'acceso a internet y DNS.',
      'too_large' => 'La consulta supera el límite de tamaño. Acortá el '
          'mensaje o empezá una conversación nueva.',
      'response_too_large' => 'La respuesta de OpenAI supera lo que la app '
          'puede recibir. Pedí una respuesta más corta.',
      'incomplete' => _incompleteMessage(reason),
      'request' => 'El servidor no aceptó el formato de la consulta. '
          'Actualizá agentdeck-ai en el servidor.',
      _ => 'OpenAI no devolvió una respuesta válida. Probá nuevamente más '
          'tarde.',
    };

/// Interprets the output of `agentdeck-ai chat`.
AssistantOutcome interpretAssistantResult(RemoteCommandResult result) {
  if (result.exitCode == 127) {
    return const AssistantFailure(
        'agentdeck-ai no está instalado en este servidor. Desplegá la release '
        'del servidor e instalalo.');
  }
  Object? response;
  try {
    response = jsonDecode(result.stdout);
  } on FormatException {
    response = null;
  }
  if (response is! Map<String, dynamic>) {
    return AssistantFailure(result.exitCode != 0 && result.stdout.isEmpty
        ? 'El asistente no está disponible en este servidor. Actualizá '
            'agentdeck-ai.'
        : 'El servidor devolvió una respuesta inesperada. Actualizá '
            'agentdeck-ai.');
  }
  final text = response['reply'];
  if (result.exitCode == 0 && text is String && text.trim().isNotEmpty) {
    final partial = response['incomplete'];
    return AssistantReply(text,
        partialReason: partial is String ? partial : null);
  }
  return AssistantFailure(_errorMessage(response['error'], response['reason']));
}

/// The SSH command failed before the server answered.
String assistantSshFailureMessage(SshFailure failure) => switch (failure.kind) {
      SshFailureKind.timeout => 'La consulta superó el tiempo de espera de '
          'SSH. No se reenvió automáticamente; OpenAI pudo haberla procesado. '
          'Tu mensaje quedó en el campo.',
      SshFailureKind.invalidProfile => 'La consulta supera el límite de '
          'tamaño. Acortá el mensaje o empezá una conversación nueva.',
      _ => 'Se cortó la conexión SSH durante la consulta. Reconectá el '
          'mismo servidor en Servers y volvé a enviar; tu mensaje quedó en el '
          'campo.',
    };
