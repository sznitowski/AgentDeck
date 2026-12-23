import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/projects/application/repo_scanner.dart';
import 'package:agentdeck/features/projects/domain/project_profile_repository.dart';
import 'package:agentdeck/features/projects/projects_page.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';

class MemoryServers implements ServerProfileRepository {
  MemoryServers(this.items);
  final List<ServerProfile> items;
  @override
  Future<List<ServerProfile>> all() async => items;
  @override
  Future<ServerProfile?> find(String id) async =>
      items.where((item) => item.id == id).firstOrNull;
  @override
  Future<void> save(ServerProfile profile) async {}
  @override
  Future<void> delete(String id) async {}
}

class MemoryProjects implements ProjectProfileRepository {
  final items = <String, ProjectProfile>{};
  @override
  Future<List<ProjectProfile>> all() async => items.values.toList();
  @override
  Future<ProjectProfile?> find(String id) async => items[id];
  @override
  Future<List<ProjectProfile>> findByServer(String serverId) async =>
      items.values.where((item) => item.serverId == serverId).toList();
  @override
  Future<void> save(ProjectProfile profile) async =>
      items[profile.id] = profile;
  @override
  Future<void> delete(String id) async => items.remove(id);
}

class ScanConnection implements SshConnectionService {
  ScanConnection(this.connectedProfileId);

  @override
  String? connectedProfileId;

  @override
  ConnectionState get state => ConnectionState.connected;

  final commands = <List<String>>[];

  @override
  Future<RemoteCommandResult> runRemoteCommand(List<String> arguments,
      {Duration timeout = const Duration(seconds: 10)}) async {
    commands.add(arguments);
    return const RemoteCommandResult(
        0,
        '/home/dev/repos/forja-back\tgit@github.com-forja-back:me/forja-back.git\n'
            '/home/dev/repos/forja-front\t\n',
        '');
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const vps = ServerProfile(
    id: 'vps',
    name: 'VPS',
    host: 'vps.example',
    username: 'dev',
    credentialId: 'c');
const other = ServerProfile(
    id: 'other',
    name: 'Otro',
    host: 'other.example',
    username: 'dev',
    credentialId: 'c');

Future<void> openAddProject(WidgetTester tester,
    SshConnectionService connection, MemoryProjects projects) async {
  tester.view.physicalSize = const Size(1200, 1600);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(MaterialApp(
      home: ProjectsPage(
          projects: projects,
          servers: MemoryServers([vps, other]),
          connection: connection)));
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Add project'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('a repository picked from ~/repos fills the project',
      (tester) async {
    final connection = ScanConnection('vps');
    final projects = MemoryProjects();
    await openAddProject(tester, connection, projects);

    await tester.tap(find.byKey(const Key('project-pick-repo')));
    await tester.pumpAndSettle();
    expect(connection.commands.single, ['sh', '-c', repoScanScript]);
    expect(find.text('forja-back'), findsOneWidget);
    expect(find.text('git@github.com:me/forja-back.git'), findsOneWidget);

    await tester.tap(find.byKey(const Key('repo-option-forja-back')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    final saved = projects.items.values.single;
    expect(saved.name, 'forja-back');
    expect(saved.workingDirectory, '/home/dev/repos/forja-back');
    expect(saved.repository, 'git@github.com:me/forja-back.git');
    expect(saved.serverId, 'vps');
  });

  testWidgets('the picker needs a connection to the chosen server',
      (tester) async {
    final connection = ScanConnection('other');
    await openAddProject(tester, connection, MemoryProjects());

    final button =
        tester.widget<TextButton>(find.byKey(const Key('project-pick-repo')));
    expect(button.onPressed, isNull);
    expect(find.textContaining('Conectá este servidor'), findsOneWidget);
    expect(connection.commands, isEmpty);
  });
}
