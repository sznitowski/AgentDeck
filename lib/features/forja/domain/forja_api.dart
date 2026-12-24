import 'forja_models.dart';

enum ForjaFailureKind {
  /// No address or no token on this device.
  notConfigured,

  /// No answer: no network, Tailscale off, wrong address or Forja stopped.
  unreachable,

  /// The token was revoked or is wrong.
  unauthorized,

  /// The token cannot do this (a read-only one).
  forbidden,
  notFound,

  /// Forja refused with an explanation in [ForjaFailure.detail].
  rejected,
  rateLimited,

  /// Something answered, but not like Forja does.
  badReply,
}

class ForjaFailure implements Exception {
  const ForjaFailure(this.kind, [this.detail]);

  final ForjaFailureKind kind;

  /// Forja's own explanation, written for the owner. Never holds the token.
  final String? detail;

  String get message => switch (kind) {
        ForjaFailureKind.notConfigured =>
          'Falta la dirección o el token de Forja. Cargalos en Settings › '
              'Forja.',
        ForjaFailureKind.unreachable =>
          'No pude llegar a Forja. Revisá que Tailscale esté conectado en '
              'este dispositivo.',
        ForjaFailureKind.unauthorized =>
          'Forja no aceptó el token. Creá uno nuevo en la web de Forja, en '
              'Ajustes, y cargalo en Settings › Forja.',
        ForjaFailureKind.forbidden =>
          detail ?? 'El token no tiene permiso para hacer esto.',
        ForjaFailureKind.notFound => detail ?? 'Eso ya no existe en Forja.',
        ForjaFailureKind.rejected => detail ?? 'Forja no aceptó el pedido.',
        ForjaFailureKind.rateLimited =>
          'Demasiados pedidos seguidos. Esperá un minuto.',
        ForjaFailureKind.badReply =>
          'La respuesta no parece de Forja. Revisá la dirección en Settings › '
              'Forja.',
      };

  @override
  String toString() => 'ForjaFailure(${kind.name})';
}

/// Forja's API for one address and token. Every call throws [ForjaFailure].
abstract interface class ForjaApi {
  /// What the token allows: `read` or `write`.
  Future<String> scope();

  /// Id of the newest event, to follow what happens from now on.
  Future<int> lastEventId();

  Future<List<ForjaProject>> projects();
  Future<ForjaProject> createProject({
    required String name,
    required String description,
    required String kind,
    required ForjaSource source,
  });
  Future<List<ForjaTemplate>> templates();
  Future<List<ForjaRunner>> runners();

  /// Newest first.
  Future<List<ForjaTask>> tasks({String? projectId, ForjaTaskStatus? status});
  Future<ForjaTask> task(String id);

  /// Repeating a call with the same [idempotencyKey] returns the first task.
  Future<ForjaTask> createTask({
    required String projectId,
    required String goal,
    required String inspiration,
    required String runner,
    required String idempotencyKey,
  });

  /// Answers once the agent has really stopped.
  Future<ForjaTask> cancelTask(String id);
  Future<ForjaDiff> diff(String taskId);
  Future<ForjaTask> revertTask(String id);

  /// The last events of a task, oldest first.
  Future<List<ForjaEvent>> taskEvents(String taskId);

  /// Live events after the cursor [after]. Ends, or fails, when the connection
  /// does; cancelling the subscription closes it. [onOpen] is called once the
  /// server accepts.
  Stream<ForjaEvent> events({
    required int after,
    String? projectId,
    String? taskId,
    void Function()? onOpen,
  });
}
