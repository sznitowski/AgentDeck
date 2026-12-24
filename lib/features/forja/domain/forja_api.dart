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

  String get title => switch (kind) {
        ForjaFailureKind.notConfigured => 'Falta conectar Forja',
        ForjaFailureKind.unreachable => 'Sin conexión con Forja',
        ForjaFailureKind.unauthorized => 'El token no sirve',
        ForjaFailureKind.forbidden => 'Sin permiso',
        ForjaFailureKind.notFound => 'No está',
        ForjaFailureKind.rejected => 'No se pudo',
        ForjaFailureKind.rateLimited => 'Demasiados pedidos',
        ForjaFailureKind.badReply => 'Eso no parece Forja',
      };

  /// Fixed by changing the address or the token.
  bool get needsSettings => switch (kind) {
        ForjaFailureKind.notConfigured ||
        ForjaFailureKind.unauthorized ||
        ForjaFailureKind.forbidden ||
        ForjaFailureKind.badReply =>
          true,
        _ => false,
      };

  /// What happened and what to do about it.
  String get message => switch (kind) {
        ForjaFailureKind.notConfigured =>
          'Cargá la dirección y el token en Settings › Forja.',
        ForjaFailureKind.unreachable =>
          '1. Revisá que el teléfono tenga internet.\n'
              '2. Abrí Tailscale y fijate que esté conectado.\n'
              '3. Si sigue igual, puede que el servidor esté apagado.',
        ForjaFailureKind.unauthorized =>
          'Lo eliminaron o está mal copiado. Creá uno nuevo en la web de '
              'Forja, en Ajustes › Acceso para otras apps, y pegalo en '
              'Settings › Forja.',
        ForjaFailureKind.forbidden =>
          '${detail ?? 'El token no permite hacer esto'}. Para cambiar cosas, '
              'creá en la web de Forja un token con permiso para hacer cambios '
              'y pegalo en Settings › Forja.',
        ForjaFailureKind.notFound => detail ?? 'Eso ya no existe en Forja.',
        ForjaFailureKind.rejected => detail ?? 'Forja no aceptó el pedido.',
        ForjaFailureKind.rateLimited => 'Esperá un minuto y probá de nuevo.',
        ForjaFailureKind.badReply =>
          'Contestó otra cosa en esa dirección. Revisala en Settings › Forja.',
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

  /// Starts a site, or does nothing if it is on. Answers once it is ready or
  /// has failed.
  Future<ForjaSite> startSite(String projectId, ForjaTarget target);
  Future<ForjaSite> stopSite(String projectId, ForjaTarget target);

  /// Address to show a running site in a web view. It works once, soon, and
  /// does not hold the token.
  Future<Uri> siteView(String projectId, ForjaTarget target);

  /// Sends a test notice to the paired phones. Returns what is missing for
  /// notices to arrive, or null when nothing is.
  Future<String?> testNotice();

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
