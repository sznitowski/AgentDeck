import 'dart:async';
import 'dart:io';

import 'package:agentdeck/app/agentdeck_app.dart';
import 'package:agentdeck/app/app_services.dart';
import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/agents/agents_page.dart';
import 'package:agentdeck/features/agents/application/agent_coordinator.dart';
import 'package:agentdeck/features/agents/providers/claude_code_provider.dart';
import 'package:agentdeck/features/agents/providers/codex_provider.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/connections/infrastructure/platform_secure_credential_store.dart';
import 'package:agentdeck/features/notifications/domain/push_device_registration.dart';
import 'package:agentdeck/features/notifications/domain/push_notification_service.dart';
import 'package:agentdeck/features/notifications/domain/push_relay_client.dart';
import 'package:agentdeck/features/notifications/domain/relay_config_repository.dart';
import 'package:agentdeck/features/notifications/infrastructure/push_notification_service_impl.dart';
import 'package:agentdeck/features/projects/domain/project_profile_repository.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:agentdeck/features/tmux/domain/tmux_models.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter_test/flutter_test.dart';

// In-memory repositories: the tabs under test never wait on real file I/O,
// which does not complete inside the widget-test fake-async zone.

class _MemorySecrets implements SecretValueBackend {
  final values = <String, String>{};
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _MemoryServers implements ServerProfileRepository {
  final items = <String, ServerProfile>{};
  @override
  Future<List<ServerProfile>> all() async => items.values.toList();
  @override
  Future<ServerProfile?> find(String id) async => items[id];
  @override
  Future<void> save(ServerProfile profile) async => items[profile.id] = profile;
  @override
  Future<void> delete(String id) async => items.remove(id);
}

class _MemoryProjects implements ProjectProfileRepository {
  final items = <String, ProjectProfile>{};
  @override
  Future<List<ProjectProfile>> all() async => items.values.toList();
  @override
  Future<ProjectProfile?> find(String id) async => items[id];
  @override
  Future<List<ProjectProfile>> findByServer(String serverId) async =>
      items.values.where((p) => p.serverId == serverId).toList();
  @override
  Future<void> save(ProjectProfile profile) async =>
      items[profile.id] = profile;
  @override
  Future<void> delete(String id) async => items.remove(id);
}

class _MemoryHosts implements KnownHostRepository {
  final items = <String, KnownHost>{};
  @override
  Future<KnownHost?> find(String hostname, int port) async =>
      items['$hostname:$port'];
  @override
  Future<void> trust(KnownHost host) async =>
      items['${host.hostname}:${host.port}'] = host;
  @override
  Future<void> revoke(String hostname, int port) async {}
  @override
  Future<void> replace(KnownHost host) async => trust(host);
  @override
  Future<void> delete(String hostname, int port) async =>
      items.remove('$hostname:$port');
  @override
  Future<void> markSeen(String hostname, int port, DateTime at) async {}
}

class _MemoryInstances implements AgentInstanceRepository {
  final items = <String, AgentInstance>{};
  @override
  Future<List<AgentInstance>> all() async => items.values.toList();
  @override
  Future<List<AgentInstance>> forServer(String serverId) async =>
      items.values.where((i) => i.serverId == serverId).toList();
  @override
  Future<List<AgentInstance>> forProject(
          String serverId, String projectId) async =>
      items.values
          .where((i) => i.serverId == serverId && i.projectId == projectId)
          .toList();
  @override
  Future<AgentInstance?> find(String id) async => items[id];
  @override
  Future<void> put(AgentInstance instance) async =>
      items[instance.id] = instance;
  @override
  Future<void> delete(String id) async => items.remove(id);
  @override
  Future<void> readCheck() async {}
}

class _MemoryTmux implements TmuxSessionRepository {
  @override
  Future<List<TmuxSessionReference>> forServer(String serverId) async => [];
  @override
  Future<void> save(TmuxSessionReference reference) async {}
  @override
  Future<void> delete(String serverId, String remoteName) async {}
  @override
  Future<void> deleteServer(String serverId) async {}
  @override
  Future<void> readCheck() async {}
}

class _MemoryRelayConfig implements RelayConfigRepository {
  @override
  Future<String?> getRelayUrl() async => null;
  @override
  Future<void> setRelayUrl(String? relayUrl) async {}
  @override
  Future<void> readCheck() async {}
}

class _OfflineRelayClient implements PushRelayClient {
  @override
  Future<Map<String, dynamic>> checkRelayHealth(
          {required String relayUrl}) async =>
      {'status': 'ok'};
  @override
  Future<RelayCallResult> exchangePairingCode(
          {required String pairingCode,
          required String installationId,
          required String relayUrl}) async =>
      const RelayCallResult(RelayCallStatus.rejected);
  @override
  Future<RelayCallResult> registerDevice(PushDeviceRegistration registration,
          {required String relayUrl,
          required String installationToken}) async =>
      const RelayCallResult(RelayCallStatus.rejected);
  @override
  Future<RelayCallResult> unregisterDevice(String deviceToken,
          {required String relayUrl,
          required String installationToken}) async =>
      const RelayCallResult(RelayCallStatus.rejected);
}

/// Simulated server: `codex` is installed with [codexVersion]; every other
/// binary is missing. [gate], when set, holds every command until completed.
class _SimulatedHandle implements SshTmuxTransportHandle {
  _SimulatedHandle(this.codexVersion, {this.gate});
  final String codexVersion;
  final Completer<void>? gate;
  final commands = <List<String>>[];
  final _done = Completer<void>();

  @override
  Future<void> get done => _done.future;
  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<TerminalSession> openTerminal(int columns, int rows) =>
      throw UnsupportedError('not used');
  @override
  Future<TerminalSession> attachTmux(String name, int columns, int rows) =>
      throw UnsupportedError('not used');

  @override
  Future<RemoteCommandResult> run(List<String> command,
      {Duration timeout = const Duration(seconds: 10)}) async {
    commands.add(command);
    await gate?.future;
    if (command.length == 3 &&
        command[0] == 'command' &&
        command[2] == 'codex') {
      return const RemoteCommandResult(0, '/usr/local/bin/codex\n', '');
    }
    if (command.length == 2 && command[0] == 'codex') {
      return RemoteCommandResult(0, 'codex-cli $codexVersion\n', '');
    }
    return const RemoteCommandResult(1, '', '');
  }
}

class _SimulatedTransport implements SshTransport {
  _SimulatedTransport(this.handles, {List<_SimulatedHandle>? sequence})
      : sequence = sequence ?? [];
  final Map<String, _SimulatedHandle> handles;

  /// When not empty, each new connection takes the next handle, whatever host.
  final List<_SimulatedHandle> sequence;
  @override
  Future<SshTransportHandle> open(
    ServerProfile profile,
    SshCredential credential,
    Future<bool> Function(String algorithm, String fingerprint) verifyHostKey,
    SshTimeouts timeouts,
  ) async {
    if (!await verifyHostKey(
        'ssh-ed25519', 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA')) {
      throw const SshFailure(SshFailureKind.hostUnknown);
    }
    return sequence.isNotEmpty ? sequence.removeAt(0) : handles[profile.host]!;
  }
}

/// Bounded settle: Home keeps spinners animating, so `pumpAndSettle` would
/// time out.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> openTab(WidgetTester tester, String label) async {
  await tester.tap(find.widgetWithText(NavigationDestination, label));
  await settle(tester);
}

void main() {
  late Directory dir;
  late _MemoryServers servers;
  late _MemoryProjects projects;
  late _SimulatedHandle handle;
  late AgentDeckServices services;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agentdeck_tabs_');
    servers = _MemoryServers();
    projects = _MemoryProjects();
    handle = _SimulatedHandle('0.9.1');
  });

  tearDown(() async => dir.delete(recursive: true));

  Future<void> openApp(WidgetTester tester) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    // Bootstrap still touches files for repositories not under test.
    services = (await tester.runAsync(() => AgentDeckServices.bootstrap(
          directory: dir,
          secretBackend: _MemorySecrets(),
          transport: _SimulatedTransport({'10.0.0.5': handle}),
          pushNotificationService: FakePushNotificationService()
            ..setAuthorizationStatus(PushAuthorizationStatus.denied),
          pushRelay: _OfflineRelayClient(),
          relayConfigRepository: _MemoryRelayConfig(),
          serverProfileRepository: servers,
          projectProfileRepository: projects,
          knownHostRepository: _MemoryHosts(),
          agentInstanceRepository: _MemoryInstances(),
        )))!;
    await tester.pumpWidget(AgentDeckApp(services: services));
    await settle(tester);
  }

  Future<void> addServerThroughUi(WidgetTester tester) async {
    await openTab(tester, 'Servers');
    await tester.tap(find.byTooltip('Add server'));
    await settle(tester);
    await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Lab');
    await tester.enterText(
        find.widgetWithText(TextField, 'Hostname'), '10.0.0.5');
    await tester.enterText(find.widgetWithText(TextField, 'Username'), 'dev');
    await tester.enterText(find.widgetWithText(TextField, 'Password'), 'pw');
    await tester.tap(find.text('Save'));
    await settle(tester);
    expect(servers.items.values.map((s) => s.name), ['Lab']);
  }

  testWidgets(
      'Projects offers the first server added after every tab was mounted',
      (tester) async {
    await openApp(tester);
    // Projects is mounted (and loaded) before any server exists.
    await openTab(tester, 'Projects');
    expect(find.text('No projects configured'), findsOneWidget);

    await addServerThroughUi(tester);

    // Home → «Ir a Projects» → «+», with no manual refresh.
    await openTab(tester, 'Home');
    await tester.tap(find.text('2. Agregá un repositorio'));
    await settle(tester);
    await tester.tap(find.text('Ir a Projects'));
    await settle(tester);
    expect(
        tester.widget<NavigationBar>(find.byType(NavigationBar)).selectedIndex,
        2);
    await tester.tap(find.byTooltip('Add project'));
    await settle(tester);

    expect(find.textContaining('Please add a Server first'), findsNothing);
    expect(find.widgetWithText(AlertDialog, 'Add Project'), findsOneWidget);
    expect(
        find.descendant(
            of: find.byType(AlertDialog), matching: find.text('Lab')),
        findsOneWidget);

    await tester.enterText(
        find.widgetWithText(TextField, 'Project Name'), 'AgentDeck');
    await tester.tap(find.text('Save'));
    await settle(tester);

    final saved = projects.items.values.single;
    expect(saved.name, 'AgentDeck');
    expect(saved.serverId, servers.items.values.single.id);
    expect(find.text('AgentDeck'), findsWidgets);
  });

  testWidgets('Agents discovers providers for a server connected elsewhere',
      (tester) async {
    await openApp(tester);
    // Agents is visited while nothing is connected.
    await openTab(tester, 'Agents');
    expect(find.text('DISCOVERED PROVIDERS (CONNECTED SERVER)'), findsNothing);

    await addServerThroughUi(tester);
    final server = servers.items.values.single;
    await services.connection.connect(server, approve: (_, __) async => true);
    await settle(tester);
    // Agents is hidden: connecting there must not probe the server yet.
    expect(handle.commands, isEmpty);

    await openTab(tester, 'Agents');
    expect(
        find.text('DISCOVERED PROVIDERS (CONNECTED SERVER)'), findsOneWidget);
    expect(find.text('OpenAI Codex'), findsOneWidget);
    expect(find.text('Version: 0.9.1'), findsOneWidget);
    final probes = handle.commands.length;
    expect(probes, greaterThan(0));

    // Coming back to the same server reuses the result instead of probing again.
    await openTab(tester, 'Home');
    await openTab(tester, 'Agents');
    expect(handle.commands.length, probes);
    expect(find.text('Version: 0.9.1'), findsOneWidget);

    // Disconnecting removes the previous server's providers.
    await services.connection.disconnect();
    await settle(tester);
    expect(find.text('DISCOVERED PROVIDERS (CONNECTED SERVER)'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'a slow discovery for the previous server never replaces '
      'the current server providers', (tester) async {
    const serverA = ServerProfile(
        id: 'srv-a',
        name: 'A',
        host: 'a.example',
        username: 'dev',
        credentialId: 'cred');
    const serverB = ServerProfile(
        id: 'srv-b',
        name: 'B',
        host: 'b.example',
        username: 'dev',
        credentialId: 'cred');
    final gate = Completer<void>();
    final slowA = _SimulatedHandle('1.0.0', gate: gate);
    final fastB = _SimulatedHandle('2.0.0');
    final secrets = _MemorySecrets();
    final credentials = PlatformSecureCredentialStore(secrets);
    await credentials.put('cred', 'pw'.codeUnits);
    final connection = SshConnectionService(
      credentials: credentials,
      knownHosts: _MemoryHosts(),
      transport: _SimulatedTransport({'a.example': slowA, 'b.example': fastB}),
    );
    addTearDown(connection.dispose);
    final coordinator = AgentCoordinator(
      connection: connection,
      tmuxReferences: _MemoryTmux(),
      instanceRepository: _MemoryInstances(),
      providers: {'codex': const CodexProvider()},
    );
    final profiles = _MemoryServers()
      ..items['srv-a'] = serverA
      ..items['srv-b'] = serverB;

    await tester.pumpWidget(MaterialApp(
        home: AgentsPage(coordinator: coordinator, serverProfiles: profiles)));
    await tester.pump();

    await connection.connect(serverA, approve: (_, __) async => true);
    await tester.pump();
    expect(slowA.commands, isNotEmpty); // A's discovery is now in flight.

    await connection.disconnect();
    await connection.connect(serverB, approve: (_, __) async => true);
    await tester.pump();
    await tester.pump();
    expect(find.text('Version: 2.0.0'), findsOneWidget);

    gate.complete(); // A's late answer arrives after the switch.
    await tester.pump();
    await tester.pump();
    expect(find.text('Version: 2.0.0'), findsOneWidget);
    expect(find.text('Version: 1.0.0'), findsNothing);
    expect(find.text('Not installed'), findsNothing);

    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'a discovery started on a dropped SSH connection never runs on '
      'or replaces the reconnection to the same server', (tester) async {
    const server = ServerProfile(
        id: 'srv-same',
        name: 'Same',
        host: 'same.example',
        username: 'dev',
        credentialId: 'cred');
    final gate = Completer<void>();
    // Two SSH connections to the same profile report different Codex versions.
    final first = _SimulatedHandle('1.0.0', gate: gate);
    final second = _SimulatedHandle('2.0.0');
    final credentials = PlatformSecureCredentialStore(_MemorySecrets());
    await credentials.put('cred', 'pw'.codeUnits);
    final connection = SshConnectionService(
      credentials: credentials,
      knownHosts: _MemoryHosts(),
      transport: _SimulatedTransport({}, sequence: [first, second]),
    );
    addTearDown(connection.dispose);
    final coordinator = AgentCoordinator(
      connection: connection,
      tmuxReferences: _MemoryTmux(),
      instanceRepository: _MemoryInstances(),
      providers: {
        'codex': const CodexProvider(),
        'claude': const ClaudeCodeProvider(),
      },
    );
    final profiles = _MemoryServers()..items[server.id] = server;
    Widget page({required bool active}) => MaterialApp(
        home: AgentsPage(
            coordinator: coordinator,
            serverProfiles: profiles,
            active: active));

    await tester.pumpWidget(page(active: true));
    await tester.pump();
    await connection.connect(server, approve: (_, __) async => true);
    await tester.pump();
    expect(first.commands, hasLength(1)); // held on the first connection

    await connection.disconnect();
    await connection.connect(server, approve: (_, __) async => true);
    await tester.pump();
    await tester.pump();
    expect(find.text('Version: 2.0.0'), findsOneWidget);
    final firstSent = first.commands.length;
    final secondSent = second.commands.length;

    gate.complete(); // the old detection gets its answer after the reconnect
    await tester.pump();
    await tester.pump();
    expect(first.commands, hasLength(firstSent));
    expect(second.commands, hasLength(secondSent),
        reason: 'the old detection must not use the new connection');
    expect(find.text('Version: 2.0.0'), findsOneWidget);
    expect(find.text('Version: 1.0.0'), findsNothing);
    expect(find.text('Not installed'), findsOneWidget); // claude, from #2 only

    // Same live connection: hiding and showing the tab reuses the result.
    await tester.pumpWidget(page(active: false));
    await tester.pumpWidget(page(active: true));
    await tester.pump();
    await tester.pump();
    expect(second.commands, hasLength(secondSent));
    expect(find.text('Version: 2.0.0'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
  });
}
