import '../../../core/domain/profiles.dart';
import '../../connections/domain/ssh_models.dart';
import '../../projects/application/repo_scanner.dart';
import '../../tmux/domain/tmux_models.dart';

/// Version of the decrypted bundle format.
const transferFormatVersion = 1;

/// How long a package can be imported after it was prepared.
const transferLifetime = Duration(minutes: 30);

const maxTransferServers = 20;
const maxTransferProjects = 200;
const maxTransferSecretChars = 16000;
const maxTransferPassphraseChars = 1024;

final _id = RegExp(r'^[A-Za-z0-9_-]{1,64}$');
final _host = RegExp(r'^[A-Za-z0-9._:\-\[\]%]{1,253}$');
final _username = RegExp(r'^[A-Za-z0-9._@-]{1,64}$');
final _algorithm = RegExp(r'^[A-Za-z0-9@.\-]{1,64}$');
final _control = RegExp(r'[\x00-\x1f\x7f]');

/// A server as it travels between devices, with its secrets.
class TransferServer {
  const TransferServer({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.environment,
    required this.method,
    this.secret,
    this.passphrase,
    this.hostIdentity,
  });

  /// Id on the source device; only links projects inside the bundle.
  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final Environment environment;
  final SshAuthenticationMethod method;

  /// Password or private key text; null when the source had none stored.
  final String? secret;
  final String? passphrase;

  /// Host key the source device verified and trusts.
  final HostIdentity? hostIdentity;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'host': host,
        'port': port,
        'username': username,
        'environment': environment.name,
        'method': method.name,
        if (secret != null) 'secret': secret,
        if (passphrase != null) 'passphrase': passphrase,
        if (hostIdentity != null)
          'hostKey': {
            'algorithm': hostIdentity!.algorithm,
            'fingerprint': hostIdentity!.fingerprint,
          },
      };

  static TransferServer fromJson(Object? json) {
    final map = _map(json);
    final secret = _optionalString(map, 'secret', maxTransferSecretChars,
        allowNewlines: true);
    final passphrase =
        _optionalString(map, 'passphrase', maxTransferPassphraseChars);
    final hostKey = map['hostKey'];
    HostIdentity? identity;
    if (hostKey != null) {
      final key = _map(hostKey);
      final algorithm = _string(key, 'algorithm', 64);
      if (!_algorithm.hasMatch(algorithm)) _bad('hostKey.algorithm');
      try {
        identity = HostIdentity(algorithm, _string(key, 'fingerprint', 60));
      } on FormatException {
        _bad('hostKey.fingerprint');
      }
    }
    final method = _enum(SshAuthenticationMethod.values, map, 'method');
    if (passphrase != null && method != SshAuthenticationMethod.privateKey) {
      _bad('passphrase');
    }
    return TransferServer(
      id: _matching(map, 'id', _id),
      name: _string(map, 'name', 80),
      host: _matching(map, 'host', _host),
      port: _port(map),
      username: _matching(map, 'username', _username),
      environment: _enum(Environment.values, map, 'environment'),
      method: method,
      secret: secret,
      passphrase: passphrase,
      hostIdentity: identity,
    );
  }
}

/// A project as it travels between devices.
class TransferProject {
  const TransferProject({
    required this.id,
    required this.name,
    required this.serverId,
    required this.workingDirectory,
    required this.environment,
    this.repository,
    this.branch,
    this.runtime,
    this.preferredAgentId,
    this.capabilities = const {},
  });

  final String id;
  final String name;

  /// [TransferServer.id] of its server inside the same bundle.
  final String serverId;
  final String workingDirectory;
  final Environment environment;
  final String? repository;
  final String? branch;
  final String? runtime;
  final String? preferredAgentId;
  final Set<String> capabilities;

  Map<String, Object?> toJson() => {
        'id': id,
        'name': name,
        'serverId': serverId,
        'workingDirectory': workingDirectory,
        'environment': environment.name,
        if (repository != null) 'repository': repository,
        if (branch != null) 'branch': branch,
        if (runtime != null) 'runtime': runtime,
        if (preferredAgentId != null) 'preferredAgentId': preferredAgentId,
        if (capabilities.isNotEmpty) 'capabilities': capabilities.toList(),
      };

  static TransferProject fromJson(Object? json) {
    final map = _map(json);
    final directory = _string(map, 'workingDirectory', 1024);
    if (!validWorkingDirectory(directory)) _bad('workingDirectory');
    final repository = _optionalString(map, 'repository', 500);
    final branch = _optionalString(map, 'branch', 200);
    if (branch != null && branch.contains(RegExp(r'\s'))) _bad('branch');
    final agent = _optionalString(map, 'preferredAgentId', 64);
    if (agent != null && !_id.hasMatch(agent)) _bad('preferredAgentId');
    final rawCapabilities = map['capabilities'];
    final capabilities = <String>{};
    if (rawCapabilities != null) {
      if (rawCapabilities is! List || rawCapabilities.length > 32) {
        _bad('capabilities');
      }
      for (final item in rawCapabilities) {
        if (item is! String || !_id.hasMatch(item)) _bad('capabilities');
        capabilities.add(item);
      }
    }
    return TransferProject(
      id: _matching(map, 'id', _id),
      name: _string(map, 'name', 80),
      serverId: _matching(map, 'serverId', _id),
      workingDirectory: directory,
      environment: _enum(Environment.values, map, 'environment'),
      repository: repository == null ? null : cleanRepositoryUrl(repository),
      branch: branch,
      runtime: _optionalString(map, 'runtime', 80),
      preferredAgentId: agent,
      capabilities: capabilities,
    );
  }
}

/// Everything one device passes to another: servers with their secrets and
/// trusted host keys, and projects.
class TransferBundle {
  const TransferBundle({
    required this.createdAt,
    required this.expiresAt,
    required this.device,
    required this.servers,
    required this.projects,
  });

  final DateTime createdAt;
  final DateTime expiresAt;

  /// Label of the source device, such as "Windows".
  final String device;
  final List<TransferServer> servers;
  final List<TransferProject> projects;

  bool expiredAt(DateTime now) => now.isAfter(expiresAt);

  Map<String, Object?> toJson() => {
        'version': transferFormatVersion,
        'createdAt': createdAt.toUtc().toIso8601String(),
        'expiresAt': expiresAt.toUtc().toIso8601String(),
        'device': device,
        'servers': [for (final server in servers) server.toJson()],
        'projects': [for (final project in projects) project.toJson()],
      };

  static TransferBundle fromJson(Object? json) {
    final map = _map(json);
    if (map['version'] != transferFormatVersion) {
      throw const TransferFailure(TransferFailureKind.unsupported);
    }
    final rawServers = map['servers'];
    final rawProjects = map['projects'];
    if (rawServers is! List || rawServers.length > maxTransferServers) {
      _bad('servers');
    }
    if (rawProjects is! List || rawProjects.length > maxTransferProjects) {
      _bad('projects');
    }
    final servers = [
      for (final item in rawServers) TransferServer.fromJson(item)
    ];
    final ids = servers.map((server) => server.id).toSet();
    if (ids.length != servers.length) _bad('servers.id');
    final projects = [
      for (final item in rawProjects) TransferProject.fromJson(item)
    ];
    if (projects.any((project) => !ids.contains(project.serverId))) {
      _bad('projects.serverId');
    }
    if (projects.map((project) => project.id).toSet().length !=
        projects.length) {
      _bad('projects.id');
    }
    if (servers.isEmpty) {
      throw const TransferFailure(TransferFailureKind.empty);
    }
    return TransferBundle(
      createdAt: _date(map, 'createdAt'),
      expiresAt: _date(map, 'expiresAt'),
      device: _string(map, 'device', 60),
      servers: servers,
      projects: projects,
    );
  }
}

enum TransferFailureKind {
  /// The package or its content is damaged or not an AgentDeck package.
  malformed,

  /// Made by a newer AgentDeck.
  unsupported,

  /// The code does not open the package (or the package was altered).
  wrongCode,
  expired,
  empty,

  /// This device's secure storage or profile files refused the change.
  storage,

  /// No connection to a server to leave or fetch the package.
  noServer,

  /// No package waiting on the server.
  notFound,
  serverFailed,
}

class TransferFailure implements Exception {
  const TransferFailure(this.kind, [this.detail]);
  final TransferFailureKind kind;
  final String? detail;

  @override
  String toString() => 'TransferFailure(${kind.name})';
}

String transferFailureMessage(TransferFailure failure) =>
    switch (failure.kind) {
      TransferFailureKind.malformed =>
        'El paquete está incompleto o no es de AgentDeck. Copialo entero de '
            'nuevo.',
      TransferFailureKind.unsupported =>
        'El paquete viene de una versión más nueva de AgentDeck. Actualizá '
            'esta app.',
      TransferFailureKind.wrongCode =>
        'El código no abre este paquete. Revisalo (son 16 caracteres) o '
            'prepará uno nuevo.',
      TransferFailureKind.expired =>
        'El paquete venció. Prepará uno nuevo en el otro dispositivo.',
      TransferFailureKind.empty => 'El paquete no trae ningún servidor.',
      TransferFailureKind.storage =>
        'No pude guardar la configuración en este dispositivo.',
      TransferFailureKind.noServer =>
        'Conectate a un servidor para dejar o buscar el paquete.',
      TransferFailureKind.notFound =>
        'No hay ningún paquete esperando en este servidor.',
      TransferFailureKind.serverFailed =>
        'El servidor no pudo guardar o leer el paquete.',
    };

Never _bad(String field) =>
    throw TransferFailure(TransferFailureKind.malformed, field);

Map<String, Object?> _map(Object? json) {
  if (json is! Map) _bad('object');
  return json.cast<String, Object?>();
}

String _string(Map<String, Object?> map, String key, int max) {
  final value = map[key];
  if (value is! String) _bad(key);
  final text = value.trim();
  if (text.isEmpty || text.length > max || _control.hasMatch(text)) _bad(key);
  return text;
}

String? _optionalString(Map<String, Object?> map, String key, int max,
    {bool allowNewlines = false}) {
  final value = map[key];
  if (value == null) return null;
  if (value is! String || value.isEmpty || value.length > max) _bad(key);
  final forbidden =
      allowNewlines ? RegExp(r'[\x00-\x08\x0b\x0c\x0e-\x1f\x7f]') : _control;
  if (forbidden.hasMatch(value)) _bad(key);
  return value;
}

String _matching(Map<String, Object?> map, String key, RegExp pattern) {
  final value = map[key];
  if (value is! String || !pattern.hasMatch(value)) _bad(key);
  return value;
}

int _port(Map<String, Object?> map) {
  final value = map['port'];
  if (value is! int || value < 1 || value > 65535) _bad('port');
  return value;
}

T _enum<T extends Enum>(List<T> values, Map<String, Object?> map, String key) {
  final value = map[key];
  for (final item in values) {
    if (item.name == value) return item;
  }
  _bad(key);
}

DateTime _date(Map<String, Object?> map, String key) {
  final value = map[key];
  final parsed = value is String ? DateTime.tryParse(value) : null;
  if (parsed == null) _bad(key);
  return parsed.toUtc();
}
