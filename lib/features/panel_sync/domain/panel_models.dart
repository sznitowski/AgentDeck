import '../../../core/domain/profiles.dart';

/// Configuration records published by the AgentDeck panel (`/api/v1`).
///
/// The panel shares configuration only. Nothing here carries a password,
/// private key, passphrase or token; SSH credentials stay in the Keychain.
class PanelServer {
  const PanelServer({
    required this.id,
    required this.name,
    required this.host,
    required this.port,
    required this.username,
    required this.environment,
    required this.authenticationMethod,
  });

  final String id;
  final String name;
  final String host;
  final int port;
  final String username;
  final Environment environment;
  final SshAuthenticationMethod authenticationMethod;
}

class PanelProject {
  const PanelProject({
    required this.id,
    required this.name,
    required this.serverId,
    required this.path,
    this.repositoryUrl,
    this.branch,
    this.preferredAgent,
    this.environment,
  });

  final String id;
  final String name;
  final String serverId;
  final String path;
  final String? repositoryUrl;
  final String? branch;
  final String? preferredAgent;
  final Environment? environment;
}

class PanelSnapshot {
  const PanelSnapshot({
    required this.revision,
    required this.servers,
    required this.projects,
    this.deletedServers = const {},
    this.deletedProjects = const {},
  });

  final int revision;
  final List<PanelServer> servers;
  final List<PanelProject> projects;
  final Set<String> deletedServers;
  final Set<String> deletedProjects;

  static final _serverId = RegExp(r'^srv_[0-9a-f]{16}$');
  static final _projectId = RegExp(r'^prj_[0-9a-f]{16}$');
  static final _control = RegExp(r'[\x00-\x1f\x7f]');

  /// Parses and validates a snapshot; throws [FormatException] on anything
  /// unexpected so a malformed or hostile response is never half-imported.
  factory PanelSnapshot.fromJson(Object? json) {
    if (json is! Map<String, dynamic>) throw const FormatException('snapshot');
    if (json['schemaVersion'] != 1) {
      throw const FormatException('unsupported schema');
    }
    final revision = json['revision'];
    if (revision is! int || revision < 0) {
      throw const FormatException('revision');
    }
    final servers = <PanelServer>[];
    for (final raw in _list(json['servers'])) {
      final row = _map(raw);
      final port = row['port'];
      if (port is! int || port < 1 || port > 65535) {
        throw const FormatException('port');
      }
      servers.add(PanelServer(
        id: _id(row['id'], _serverId),
        name: _text(row['name'], 80),
        host: _text(row['host'], 253),
        port: port,
        username: _text(row['username'], 32),
        environment: _environment(row['environment']),
        authenticationMethod: switch (row['authMethod']) {
          'privateKey' => SshAuthenticationMethod.privateKey,
          'password' => SshAuthenticationMethod.password,
          _ => throw const FormatException('authMethod'),
        },
      ));
    }
    final serverIds = {for (final s in servers) s.id};
    if (serverIds.length != servers.length) {
      throw const FormatException('duplicate server');
    }
    final projects = <PanelProject>[];
    for (final raw in _list(json['projects'])) {
      final row = _map(raw);
      final serverId = _id(row['serverId'], _serverId);
      if (!serverIds.contains(serverId)) {
        throw const FormatException('project server');
      }
      final path = _text(row['path'], 1024);
      if (!path.startsWith('/')) throw const FormatException('path');
      projects.add(PanelProject(
        id: _id(row['id'], _projectId),
        name: _text(row['name'], 80),
        serverId: serverId,
        path: path,
        repositoryUrl: _optional(row['repositoryUrl'], 500),
        branch: _optional(row['branch'], 200),
        preferredAgent: _optional(row['preferredAgent'], 40),
        environment: row['environment'] == null
            ? null
            : _environment(row['environment']),
      ));
    }
    if ({for (final p in projects) p.id}.length != projects.length) {
      throw const FormatException('duplicate project');
    }
    final deleted = json['deleted'];
    final deletedMap =
        deleted == null ? const <String, dynamic>{} : _map(deleted);
    return PanelSnapshot(
      revision: revision,
      servers: servers,
      projects: projects,
      deletedServers: {
        for (final id in _list(deletedMap['servers'] ?? const []))
          _id(id, _serverId)
      },
      deletedProjects: {
        for (final id in _list(deletedMap['projects'] ?? const []))
          _id(id, _projectId)
      },
    );
  }

  static List<dynamic> _list(Object? value) {
    if (value is! List) throw const FormatException('list');
    return value;
  }

  static Map<String, dynamic> _map(Object? value) {
    if (value is! Map<String, dynamic>) throw const FormatException('object');
    return value;
  }

  static String _id(Object? value, RegExp pattern) {
    if (value is! String || !pattern.hasMatch(value)) {
      throw const FormatException('id');
    }
    return value;
  }

  static String _text(Object? value, int max) {
    if (value is! String) throw const FormatException('text');
    final text = value.trim();
    if (text.isEmpty || text.length > max || _control.hasMatch(text)) {
      throw const FormatException('text');
    }
    return text;
  }

  static String? _optional(Object? value, int max) =>
      value == null ? null : _text(value, max);

  static Environment _environment(Object? value) => switch (value) {
        'development' => Environment.development,
        'staging' => Environment.staging,
        'production' => Environment.production,
        _ => throw const FormatException('environment'),
      };
}
