import 'dart:convert';
import 'dart:math';

import '../../../core/domain/profiles.dart';
import '../../../core/domain/remote_contracts.dart';
import '../../notifications/domain/relay_url_policy.dart';
import '../../projects/domain/project_profile_repository.dart';
import '../../servers/domain/server_profile_repository.dart';
import '../domain/panel_models.dart';
import '../domain/panel_sync_repositories.dart';
import 'panel_sync_planner.dart';

class PanelPreview {
  const PanelPreview(this.status, {this.plan});
  final PanelCallStatus status;
  final PanelSyncPlan? plan;
}

class PanelApplyResult {
  const PanelApplyResult({
    required this.created,
    required this.updated,
    required this.associated,
    required this.detached,
    required this.serversMissingCredential,
  });

  final int created;
  final int updated;
  final int associated;
  final int detached;

  /// Imported or associated servers that still need an SSH credential here.
  final int serversMissingCredential;
}

/// Pairs this device with the panel and imports its configuration on demand.
///
/// - The panel is the source of truth for shared fields (names, host, port,
///   user, environment, project path, repository, branch, preferred agent).
/// - Device-only data is never touched: SSH credentials and passphrases,
///   trusted host keys, tmux references and agent instances.
/// - Nothing changes until [apply] is called with a plan the user confirmed.
/// - Records deleted in the panel are unlinked, not deleted from the device.
class PanelSyncService {
  PanelSyncService({
    required this.client,
    required this.credentials,
    required this.connections,
    required this.links,
    required this.servers,
    required this.projects,
    DateTime Function()? clock,
    String Function()? newId,
  })  : _clock = clock ?? DateTime.now,
        _newId = newId ?? _randomId;

  final PanelClient client;
  final SecureCredentialStore credentials;
  final PanelConnectionRepository connections;
  final PanelLinkRepository links;
  final ServerProfileRepository servers;
  final ProjectProfileRepository projects;
  final DateTime Function() _clock;
  final String Function() _newId;

  static String _randomId() {
    final random = Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  /// Keychain reference of the device token for one panel origin.
  static String tokenReference(String origin) => 'panel_device_token@$origin';

  Future<PanelConnection?> current() => connections.get();

  /// Exchanges a one-time [code] for a device token kept in the Keychain.
  Future<PanelCallStatus> pair(String url, String code,
      {required String deviceName, required String platform}) async {
    final origin = RelayUrlPolicy.normalize(url);
    if (origin == null) return PanelCallStatus.insecureUrl;
    final result = await client.pair(
        origin: origin,
        code: code.trim(),
        deviceName: deviceName,
        platform: platform);
    final token = result.deviceToken;
    final deviceId = result.deviceId;
    if (result.status != PanelCallStatus.ok ||
        token == null ||
        deviceId == null) {
      return result.status == PanelCallStatus.ok
          ? PanelCallStatus.invalidResponse
          : result.status;
    }
    final previous = await connections.get();
    if (previous != null && previous.origin != origin) {
      await credentials.delete(tokenReference(previous.origin));
    }
    await credentials.put(tokenReference(origin), utf8.encode(token));
    await connections.save(PanelConnection(
        origin: origin, deviceId: deviceId, pairedAt: _clock()));
    return PanelCallStatus.ok;
  }

  /// Downloads the panel configuration and compares it with this device.
  Future<PanelPreview> preview() async {
    final connection = await connections.get();
    if (connection == null)
      return const PanelPreview(PanelCallStatus.unauthorized);
    final stored = await credentials.get(tokenReference(connection.origin));
    if (stored == null) return const PanelPreview(PanelCallStatus.unauthorized);
    final result = await client.snapshot(
        origin: connection.origin, deviceToken: utf8.decode(stored));
    if (result.status == PanelCallStatus.unauthorized) {
      // Revoked in the panel: the token is useless, forget it.
      await credentials.delete(tokenReference(connection.origin));
      return const PanelPreview(PanelCallStatus.unauthorized);
    }
    final snapshot = result.snapshot;
    if (result.status != PanelCallStatus.ok || snapshot == null) {
      return PanelPreview(result.status == PanelCallStatus.ok
          ? PanelCallStatus.invalidResponse
          : result.status);
    }
    return PanelPreview(PanelCallStatus.ok,
        plan: planPanelSync(
          origin: connection.origin,
          snapshot: snapshot,
          localServers: await servers.all(),
          localProjects: await projects.all(),
          links: await links.all(connection.origin),
        ));
  }

  /// Applies a previewed plan. [declined] holds panel server/project ids whose
  /// association the user rejected; those are imported as separate profiles.
  Future<PanelApplyResult> apply(PanelSyncPlan plan,
      {Set<String> declined = const {}}) async {
    var created = 0, updated = 0, associated = 0, missing = 0;
    final serverIds = <String, String>{};
    final serverEnvironment = <String, Environment>{};
    final declinedServers = <String>{};

    for (final change in plan.servers) {
      final panel = change.panel;
      serverEnvironment[panel.id] = panel.environment;
      final local = change.local;
      final associate = change.action == PanelChangeAction.associate &&
          !declined.contains(panel.id);
      if (change.action == PanelChangeAction.associate && !associate) {
        declinedServers.add(panel.id);
      }
      if (local != null &&
          (change.action == PanelChangeAction.unchanged ||
              change.action == PanelChangeAction.update ||
              associate)) {
        serverIds[panel.id] = local.id;
        if (change.action != PanelChangeAction.unchanged) {
          await servers.save(_mergeServer(panel, local));
          change.action == PanelChangeAction.update ? updated++ : associated++;
        }
        if (change.action != PanelChangeAction.unchanged || associate) {
          await links.save(PanelLink(
              origin: plan.origin,
              kind: PanelRecordKind.server,
              panelId: panel.id,
              localId: local.id));
        }
        if (local.credentialId.isEmpty) missing++;
        continue;
      }
      final id = _newId();
      await servers.save(ServerProfile(
        id: id,
        name: panel.name,
        host: panel.host,
        port: panel.port,
        username: panel.username,
        environment: panel.environment,
        authenticationMethod: panel.authenticationMethod,
        credentialId: '',
      ));
      await links.save(PanelLink(
          origin: plan.origin,
          kind: PanelRecordKind.server,
          panelId: panel.id,
          localId: id));
      serverIds[panel.id] = id;
      created++;
      missing++;
    }

    for (final change in plan.projects) {
      final panel = change.panel;
      final serverId = serverIds[panel.serverId]!;
      final environment =
          panel.environment ?? serverEnvironment[panel.serverId]!;
      final local = change.local;
      final associate = change.action == PanelChangeAction.associate &&
          !declined.contains(panel.id) &&
          !declinedServers.contains(panel.serverId);
      if (local != null &&
          (change.action == PanelChangeAction.unchanged ||
              change.action == PanelChangeAction.update ||
              associate)) {
        if (change.action != PanelChangeAction.unchanged) {
          await projects.save(_mergeProject(panel, serverId, environment,
              id: local.id, keep: local));
          await links.save(PanelLink(
              origin: plan.origin,
              kind: PanelRecordKind.project,
              panelId: panel.id,
              localId: local.id));
          change.action == PanelChangeAction.update ? updated++ : associated++;
        }
        continue;
      }
      final id = _newId();
      await projects.save(_mergeProject(panel, serverId, environment, id: id));
      await links.save(PanelLink(
          origin: plan.origin,
          kind: PanelRecordKind.project,
          panelId: panel.id,
          localId: id));
      created++;
    }

    for (final detachment in plan.detachments) {
      await links.delete(plan.origin, detachment.kind, detachment.panelId);
    }

    final connection = await connections.get();
    if (connection != null && connection.origin == plan.origin) {
      await connections.save(connection.synced(_clock(), plan.revision));
    }
    return PanelApplyResult(
      created: created,
      updated: updated,
      associated: associated,
      detached: plan.detachments.length,
      serversMissingCredential: missing,
    );
  }

  /// Forgets the panel on this device. Imported profiles and their links stay,
  /// so pairing again later updates them instead of duplicating them.
  Future<void> unlink() async {
    final connection = await connections.get();
    if (connection == null) return;
    await credentials.delete(tokenReference(connection.origin));
    await connections.clear();
  }

  Future<bool> hasToken() async {
    final connection = await connections.get();
    if (connection == null) return false;
    return await credentials.get(tokenReference(connection.origin)) != null;
  }

  ServerProfile _mergeServer(PanelServer panel, ServerProfile local) {
    final keepMethod = local.credentialId.isNotEmpty &&
        local.authenticationMethod != panel.authenticationMethod;
    return ServerProfile(
      id: local.id,
      name: panel.name,
      host: panel.host,
      port: panel.port,
      username: panel.username,
      environment: panel.environment,
      authenticationMethod:
          keepMethod ? local.authenticationMethod : panel.authenticationMethod,
      credentialId: local.credentialId,
      passphraseCredentialId: local.passphraseCredentialId,
    );
  }

  ProjectProfile _mergeProject(
      PanelProject panel, String serverId, Environment environment,
      {required String id, ProjectProfile? keep}) {
    return ProjectProfile(
      id: id,
      name: panel.name,
      serverId: serverId,
      workingDirectory: panel.path,
      environment: environment,
      executionPolicy: ExecutionPolicy(environment: environment),
      repository: panel.repositoryUrl,
      branch: panel.branch,
      runtime: keep?.runtime,
      preferredAgentId: panel.preferredAgent,
      capabilities: keep?.capabilities ?? const {},
    );
  }
}
