import '../../../core/domain/profiles.dart';
import '../domain/panel_models.dart';
import '../domain/panel_sync_repositories.dart';

/// What importing one panel record would do on this device.
enum PanelChangeAction {
  /// New local profile (servers start without an SSH credential).
  create,

  /// Linked local profile whose shared fields differ from the panel.
  update,

  /// Linked local profile already matching the panel.
  unchanged,

  /// Unlinked local profile with the same identity: the user may associate it
  /// (keeping its credential) or import the panel record separately.
  associate,
}

class PanelServerChange {
  const PanelServerChange({
    required this.panel,
    required this.action,
    this.local,
    this.changedFields = const [],
    this.keepsLocalMethod = false,
  });

  final PanelServer panel;
  final PanelChangeAction action;

  /// Linked or matching local profile; null for [PanelChangeAction.create].
  final ServerProfile? local;
  final List<String> changedFields;

  /// The panel expects a different SSH method than the credential this device
  /// already has; the local method and credential are kept.
  final bool keepsLocalMethod;
}

class PanelProjectChange {
  const PanelProjectChange({
    required this.panel,
    required this.action,
    required this.serverName,
    this.local,
    this.changedFields = const [],
  });

  final PanelProject panel;
  final PanelChangeAction action;
  final String serverName;
  final ProjectProfile? local;
  final List<String> changedFields;
}

/// A local profile whose panel record was deleted. The profile is kept on the
/// device; only the link is removed.
class PanelDetachment {
  const PanelDetachment(this.kind, this.panelId, this.localName);
  final PanelRecordKind kind;
  final String panelId;
  final String? localName;
}

class PanelSyncPlan {
  const PanelSyncPlan({
    required this.origin,
    required this.revision,
    required this.servers,
    required this.projects,
    required this.detachments,
  });

  final String origin;
  final int revision;
  final List<PanelServerChange> servers;
  final List<PanelProjectChange> projects;
  final List<PanelDetachment> detachments;

  bool get hasChanges =>
      detachments.isNotEmpty ||
      [...servers.map((c) => c.action), ...projects.map((c) => c.action)]
          .any((a) => a != PanelChangeAction.unchanged);
}

String _normalizePath(String path) {
  final trimmed = path.trim();
  if (trimmed.length > 1 && trimmed.endsWith('/')) {
    return trimmed.substring(0, trimmed.length - 1);
  }
  return trimmed;
}

/// Pure comparison between a panel snapshot and local data.
PanelSyncPlan planPanelSync({
  required String origin,
  required PanelSnapshot snapshot,
  required List<ServerProfile> localServers,
  required List<ProjectProfile> localProjects,
  required List<PanelLink> links,
}) {
  final serverLinks = {
    for (final l in links)
      if (l.kind == PanelRecordKind.server) l.panelId: l.localId
  };
  final projectLinks = {
    for (final l in links)
      if (l.kind == PanelRecordKind.project) l.panelId: l.localId
  };
  final localServerById = {for (final s in localServers) s.id: s};
  final localProjectById = {for (final p in localProjects) p.id: p};
  final linkedServerIds = serverLinks.values.toSet();
  final linkedProjectIds = projectLinks.values.toSet();
  final panelServerById = {for (final s in snapshot.servers) s.id: s};

  // Local server each panel server would end up as (null: a new profile).
  final serverTargets = <String, ServerProfile?>{};
  final serverChanges = <PanelServerChange>[];
  final claimed = <String>{};
  for (final panel in snapshot.servers) {
    final linked = localServerById[serverLinks[panel.id]];
    if (linked != null) {
      serverTargets[panel.id] = linked;
      final (fields, keeps) = _serverDiff(panel, linked);
      serverChanges.add(PanelServerChange(
        panel: panel,
        action: fields.isEmpty
            ? PanelChangeAction.unchanged
            : PanelChangeAction.update,
        local: linked,
        changedFields: fields,
        keepsLocalMethod: keeps,
      ));
      continue;
    }
    ServerProfile? match;
    for (final candidate in localServers) {
      if (!linkedServerIds.contains(candidate.id) &&
          !claimed.contains(candidate.id) &&
          candidate.host.trim().toLowerCase() == panel.host.toLowerCase() &&
          candidate.port == panel.port &&
          candidate.username.trim() == panel.username) {
        match = candidate;
        break;
      }
    }
    if (match != null) {
      claimed.add(match.id);
      serverTargets[panel.id] = match;
      final (fields, keeps) = _serverDiff(panel, match);
      serverChanges.add(PanelServerChange(
        panel: panel,
        action: PanelChangeAction.associate,
        local: match,
        changedFields: fields,
        keepsLocalMethod: keeps,
      ));
    } else {
      serverTargets[panel.id] = null;
      serverChanges.add(
          PanelServerChange(panel: panel, action: PanelChangeAction.create));
    }
  }

  final projectChanges = <PanelProjectChange>[];
  final claimedProjects = <String>{};
  for (final panel in snapshot.projects) {
    final server = panelServerById[panel.serverId]!;
    final targetServer = serverTargets[panel.serverId];
    final linked = localProjectById[projectLinks[panel.id]];
    if (linked != null) {
      final fields = _projectDiff(panel, server, linked, targetServer?.id);
      projectChanges.add(PanelProjectChange(
        panel: panel,
        action: fields.isEmpty
            ? PanelChangeAction.unchanged
            : PanelChangeAction.update,
        serverName: server.name,
        local: linked,
        changedFields: fields,
      ));
      continue;
    }
    ProjectProfile? match;
    if (targetServer != null) {
      for (final candidate in localProjects) {
        if (!linkedProjectIds.contains(candidate.id) &&
            !claimedProjects.contains(candidate.id) &&
            candidate.serverId == targetServer.id &&
            _normalizePath(candidate.workingDirectory) ==
                _normalizePath(panel.path)) {
          match = candidate;
          break;
        }
      }
    }
    if (match != null) {
      claimedProjects.add(match.id);
      projectChanges.add(PanelProjectChange(
        panel: panel,
        action: PanelChangeAction.associate,
        serverName: server.name,
        local: match,
        changedFields: _projectDiff(panel, server, match, targetServer!.id),
      ));
    } else {
      projectChanges.add(PanelProjectChange(
          panel: panel,
          action: PanelChangeAction.create,
          serverName: server.name));
    }
  }

  final detachments = <PanelDetachment>[];
  for (final link in links) {
    final stillPublished = link.kind == PanelRecordKind.server
        ? panelServerById.containsKey(link.panelId)
        : snapshot.projects.any((p) => p.id == link.panelId);
    if (stillPublished) continue;
    final name = link.kind == PanelRecordKind.server
        ? localServerById[link.localId]?.name
        : localProjectById[link.localId]?.name;
    detachments.add(PanelDetachment(link.kind, link.panelId, name));
  }

  return PanelSyncPlan(
    origin: origin,
    revision: snapshot.revision,
    servers: serverChanges,
    projects: projectChanges,
    detachments: detachments,
  );
}

/// Changed shared fields; the SSH method only counts when this device has no
/// credential yet (otherwise the local method and credential win).
(List<String>, bool) _serverDiff(PanelServer panel, ServerProfile local) {
  final fields = <String>[
    if (local.name != panel.name) 'name',
    if (local.host.trim().toLowerCase() != panel.host.toLowerCase()) 'host',
    if (local.port != panel.port) 'port',
    if (local.username != panel.username) 'username',
    if (local.environment != panel.environment) 'environment',
  ];
  var keeps = false;
  if (local.authenticationMethod != panel.authenticationMethod) {
    if (local.credentialId.isEmpty) {
      fields.add('authMethod');
    } else {
      keeps = true;
    }
  }
  return (fields, keeps);
}

List<String> _projectDiff(PanelProject panel, PanelServer server,
    ProjectProfile local, String? localServerId) {
  return [
    if (local.name != panel.name) 'name',
    if (localServerId == null || local.serverId != localServerId) 'server',
    if (_normalizePath(local.workingDirectory) != _normalizePath(panel.path))
      'path',
    if (local.repository != panel.repositoryUrl) 'repository',
    if (local.branch != panel.branch) 'branch',
    if (local.preferredAgentId != panel.preferredAgent) 'preferredAgent',
    if (local.environment != (panel.environment ?? server.environment))
      'environment',
  ];
}
