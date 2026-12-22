// Shared fakes for panel sync tests. Values are fictitious.

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/panel_sync/application/panel_sync_planner.dart';
import 'package:agentdeck/features/panel_sync/application/panel_sync_service.dart';
import 'package:agentdeck/features/panel_sync/domain/panel_models.dart';
import 'package:agentdeck/features/panel_sync/domain/panel_sync_repositories.dart';
import 'package:agentdeck/features/projects/domain/project_profile_repository.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:flutter_test/flutter_test.dart';

const origin = 'https://panel.example.com';
const srv = 'srv_00000000000000a1';
const prjApi = 'prj_00000000000000b1';
const prjWeb = 'prj_00000000000000b2';

Map<String, dynamic> snapshotJson({
  int revision = 3,
  String branch = 'main',
  String authMethod = 'privateKey',
  bool withServer = true,
  List<String> deletedServers = const [],
  List<String> deletedProjects = const [],
}) =>
    {
      'schemaVersion': 1,
      'revision': revision,
      'servers': [
        if (withServer)
          {
            'id': srv,
            'name': 'VPS lab',
            'host': 'lab.example.com',
            'port': 22,
            'username': 'dev',
            'environment': 'production',
            'authMethod': authMethod,
          }
      ],
      'projects': [
        if (withServer) ...[
          {
            'id': prjApi,
            'name': 'API',
            'serverId': srv,
            'path': '/home/dev/api',
            'repositoryUrl': 'https://github.com/example/api.git',
            'branch': branch,
            'preferredAgent': 'claude',
            'environment': null,
          },
          {
            'id': prjWeb,
            'name': 'Sitio',
            'serverId': srv,
            'path': '/home/dev/sitio',
            'repositoryUrl': null,
            'branch': 'develop',
            'preferredAgent': null,
            'environment': 'staging',
          },
        ]
      ],
      'deleted': {'servers': deletedServers, 'projects': deletedProjects},
    };

class MemoryServers implements ServerProfileRepository {
  final values = <String, ServerProfile>{};
  @override
  Future<List<ServerProfile>> all() async => values.values.toList();
  @override
  Future<ServerProfile?> find(String id) async => values[id];
  @override
  Future<void> save(ServerProfile profile) async =>
      values[profile.id] = profile;
  @override
  Future<void> delete(String id) async => values.remove(id);
}

class MemoryProjects implements ProjectProfileRepository {
  final values = <String, ProjectProfile>{};
  @override
  Future<List<ProjectProfile>> all() async => values.values.toList();
  @override
  Future<ProjectProfile?> find(String id) async => values[id];
  @override
  Future<List<ProjectProfile>> findByServer(String serverId) async =>
      values.values.where((p) => p.serverId == serverId).toList();
  @override
  Future<void> save(ProjectProfile profile) async =>
      values[profile.id] = profile;
  @override
  Future<void> delete(String id) async => values.remove(id);
}

class MemoryCredentials implements SecureCredentialStore {
  final values = <String, List<int>>{};
  @override
  Future<void> put(String reference, List<int> secret) async =>
      values[reference] = secret;
  @override
  Future<List<int>?> get(String reference) async => values[reference];
  @override
  Future<void> delete(String reference) async => values.remove(reference);
}

class MemoryLinks implements PanelLinkRepository {
  final values = <PanelLink>[];
  @override
  Future<List<PanelLink>> all(String origin) async =>
      values.where((l) => l.origin == origin).toList();
  @override
  Future<void> save(PanelLink link) async {
    values.removeWhere((l) =>
        l.origin == link.origin &&
        l.kind == link.kind &&
        l.panelId == link.panelId);
    values.add(link);
  }

  @override
  Future<void> delete(
          String origin, PanelRecordKind kind, String panelId) async =>
      values.removeWhere(
          (l) => l.origin == origin && l.kind == kind && l.panelId == panelId);
}

class MemoryConnection implements PanelConnectionRepository {
  PanelConnection? value;
  @override
  Future<PanelConnection?> get() async => value;
  @override
  Future<void> save(PanelConnection connection) async => value = connection;
  @override
  Future<void> clear() async => value = null;
}

class FakePanelClient implements PanelClient {
  Map<String, dynamic> json = snapshotJson();
  String? validCode = 'ABCD-EFGH-IJKL-MNOP';
  bool revoked = false;
  String? lastToken;

  @override
  Future<PanelPairResult> pair(
      {required String origin,
      required String code,
      required String deviceName,
      required String platform}) async {
    if (code != validCode) {
      return const PanelPairResult(PanelCallStatus.invalidCode);
    }
    validCode = null; // single use
    return const PanelPairResult(PanelCallStatus.ok,
        deviceId: 'dev_0000000000000001', deviceToken: 'add_secret-token');
  }

  @override
  Future<PanelSnapshotResult> snapshot(
      {required String origin, required String deviceToken}) async {
    lastToken = deviceToken;
    if (revoked) return const PanelSnapshotResult(PanelCallStatus.unauthorized);
    return PanelSnapshotResult(PanelCallStatus.ok,
        snapshot: PanelSnapshot.fromJson(json));
  }
}

class Harness {
  final client = FakePanelClient();
  final credentials = MemoryCredentials();
  final connection = MemoryConnection();
  final links = MemoryLinks();
  final servers = MemoryServers();
  final projects = MemoryProjects();
  var _ids = 0;
  late final service = PanelSyncService(
    client: client,
    credentials: credentials,
    connections: connection,
    links: links,
    servers: servers,
    projects: projects,
    newId: () => 'local${++_ids}',
  );

  Future<PanelSyncPlan> pairAndPreview() async {
    expect(
        await service.pair('$origin/', 'ABCD-EFGH-IJKL-MNOP',
            deviceName: 'iPhone', platform: 'ios'),
        PanelCallStatus.ok);
    final preview = await service.preview();
    expect(preview.status, PanelCallStatus.ok);
    return preview.plan!;
  }
}

List<PanelChangeAction> actions(PanelSyncPlan plan) => [
      ...plan.servers.map((c) => c.action),
      ...plan.projects.map((c) => c.action)
    ];
