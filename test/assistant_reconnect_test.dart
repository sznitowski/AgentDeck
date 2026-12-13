import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentdeck/app/agentdeck_app.dart';
import 'package:agentdeck/app/app_services.dart';
import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/connections/infrastructure/platform_secure_credential_store.dart';
import 'package:agentdeck/features/notifications/domain/push_device_registration.dart';
import 'package:agentdeck/features/notifications/domain/push_notification_service.dart';
import 'package:agentdeck/features/notifications/domain/push_relay_client.dart';
import 'package:agentdeck/features/notifications/domain/relay_config_repository.dart';
import 'package:agentdeck/features/notifications/infrastructure/push_notification_service_impl.dart';
import 'package:agentdeck/features/projects/domain/project_profile_repository.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// In-memory storage so the screens under test never wait on file I/O, which
// does not complete inside the widget-test fake-async zone.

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
  @override
  Future<List<ProjectProfile>> all() async => [];
  @override
  Future<ProjectProfile?> find(String id) async => null;
  @override
  Future<List<ProjectProfile>> findByServer(String serverId) async => [];
  @override
  Future<void> save(ProjectProfile profile) async {}
  @override
  Future<void> delete(String id) async {}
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
  @override
  Future<List<AgentInstance>> all() async => [];
  @override
  Future<List<AgentInstance>> forServer(String serverId) async => [];
  @override
  Future<List<AgentInstance>> forProject(
          String serverId, String projectId) async =>
      [];
  @override
  Future<AgentInstance?> find(String id) async => null;
  @override
  Future<void> put(AgentInstance instance) async {}
  @override
  Future<void> delete(String id) async {}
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

/// One simulated SSH connection. `agentdeck-ai chat` calls go to [answer]
/// (a successful reply by default); other commands report "not found".
class _Connection
    implements SshTmuxTransportHandle, SshAssistantTransportHandle {
  _Connection(this.name);
  final String name;
  final payloads = <String>[];
  late Future<RemoteCommandResult> Function(String payload) answer =
      (_) async => RemoteCommandResult(
          0, '${jsonEncode({'reply': 'respuesta de $name'})}\n', '');
  final _done = Completer<void>();

  @override
  Future<RemoteCommandResult> askAssistant(String payload) {
    payloads.add(payload);
    return answer(payload);
  }

  /// The network drops this connection.
  Future<void> drop() => close();

  @override
  Future<void> get done => _done.future;
  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }

  @override
  Future<RemoteCommandResult> run(List<String> command,
          {Duration timeout = const Duration(seconds: 10)}) async =>
      const RemoteCommandResult(127, '', '');
  @override
  Future<TerminalSession> openTerminal(int columns, int rows) =>
      throw UnsupportedError('not used');
  @override
  Future<TerminalSession> attachTmux(String name, int columns, int rows) =>
      throw UnsupportedError('not used');
}

/// Each new SSH connection takes the next simulated connection in order.
class _Transport implements SshTransport {
  _Transport(this.connections);
  final List<_Connection> connections;
  final opened = <String>[];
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
    opened.add(profile.id);
    return connections.removeAt(0);
  }
}

/// Bounded settle: Home keeps spinners animating, so `pumpAndSettle` would
/// time out.
Future<void> settle(WidgetTester tester) async {
  for (var i = 0; i < 8; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

const _serverA = ServerProfile(
    id: 'srv-a',
    name: 'Lab A',
    host: 'a.example',
    username: 'dev',
    credentialId: 'cred');
const _serverB = ServerProfile(
    id: 'srv-b',
    name: 'Lab B',
    host: 'b.example',
    username: 'dev',
    credentialId: 'cred');

void main() {
  late Directory dir;
  late List<_Connection> connections;
  late _Transport transport;

  setUp(() async {
    dir = await Directory.systemTemp.createTemp('agentdeck_assistant_');
  });

  tearDown(() async => dir.delete(recursive: true));

  Future<void> openApp(WidgetTester tester) async {
    // Created inside the test zone so a dropped connection reaches the
    // service (completions from setUp would never run under fake async).
    connections = [
      _Connection('A1'),
      _Connection('A2'),
      _Connection('B1'),
      _Connection('A3'),
      _Connection('B2'),
    ];
    transport = _Transport([...connections]);
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final servers = _MemoryServers()
      ..items[_serverA.id] = _serverA
      ..items[_serverB.id] = _serverB;
    final secrets = _MemorySecrets();
    await PlatformSecureCredentialStore(secrets).put('cred', utf8.encode('pw'));
    // Bootstrap still touches files for repositories not under test.
    final services = (await tester.runAsync(() => AgentDeckServices.bootstrap(
          directory: dir,
          secretBackend: secrets,
          transport: transport,
          pushNotificationService: FakePushNotificationService()
            ..setAuthorizationStatus(PushAuthorizationStatus.denied),
          pushRelay: _OfflineRelayClient(),
          relayConfigRepository: _MemoryRelayConfig(),
          serverProfileRepository: servers,
          projectProfileRepository: _MemoryProjects(),
          knownHostRepository: _MemoryHosts(),
          agentInstanceRepository: _MemoryInstances(),
        )))!;
    await tester.pumpWidget(AgentDeckApp(services: services));
    await settle(tester);
  }

  Future<void> connectInServers(WidgetTester tester, String name,
      {bool disconnectFirst = false}) async {
    await tester.tap(find.widgetWithText(NavigationDestination, 'Servers'));
    await settle(tester);
    if (disconnectFirst) {
      await tester.tap(find.widgetWithText(OutlinedButton, 'Disconnect'));
      await settle(tester);
    }
    await tester.tap(find.widgetWithText(ListTile, name));
    await settle(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await settle(tester);
    final trust = find.text('Trust & Connect');
    if (trust.evaluate().isNotEmpty) {
      await tester.tap(trust);
      await settle(tester);
    }
    expect(find.text('connection: CONNECTED'), findsOneWidget);
  }

  Future<void> openAssistant(WidgetTester tester) async {
    await tester.tap(find.widgetWithText(NavigationDestination, 'Home'));
    await settle(tester);
    await tester.tap(find.text('Asistente IA'));
    await settle(tester);
    expect(find.text('Asistente OpenAI'), findsOneWidget);
  }

  Future<void> leaveAssistant(WidgetTester tester) async {
    await tester.pageBack();
    await settle(tester);
  }

  String draft(WidgetTester tester) =>
      tester.widget<TextField>(find.byType(TextField)).controller!.text;

  Future<void> send(WidgetTester tester, String text) async {
    await tester.enterText(find.byType(TextField), text);
    await tester.tap(find.byTooltip('Enviar a OpenAI'));
    await settle(tester);
  }

  testWidgets(
      'an SSH cut while sending keeps the draft through a reconnect, '
      'with no second send', (tester) async {
    await openApp(tester);
    await connectInServers(tester, 'Lab A');
    await openAssistant(tester);
    await send(tester, 'primera consulta');
    expect(find.text('respuesta de A1'), findsOneWidget);

    // The network drops the connection while the next query is in flight.
    final a1 = connections[0];
    a1.answer = (_) async {
      await a1.drop();
      throw const SshFailure(SshFailureKind.closed);
    };
    await send(tester, 'segunda consulta');
    expect(find.textContaining('Se cortó la conexión SSH'), findsOneWidget);
    expect(draft(tester), 'segunda consulta');

    // Out to Servers, reconnect to the same profile, back to the assistant.
    await leaveAssistant(tester);
    await connectInServers(tester, 'Lab A');
    await openAssistant(tester);

    expect(draft(tester), 'segunda consulta');
    expect(find.text('respuesta de A1'), findsOneWidget);
    expect(find.textContaining('Se cortó la conexión SSH'), findsNothing);
    await settle(tester);
    expect(a1.payloads, hasLength(2));
    expect(connections[1].payloads, isEmpty, reason: 'nothing is resent');

    // Only an explicit tap sends it, over the new connection, with history.
    await tester.tap(find.byTooltip('Enviar a OpenAI'));
    await settle(tester);
    expect(connections[1].payloads, hasLength(1));
    final sent = jsonDecode(connections[1].payloads.single) as List;
    expect(sent.first, {'role': 'user', 'content': 'primera consulta'});
    expect(sent.last, {'role': 'user', 'content': 'segunda consulta'});
    expect(find.text('respuesta de A2'), findsOneWidget);
    expect(draft(tester), isEmpty);
    expect(transport.opened, ['srv-a', 'srv-a']);
  });

  testWidgets(
      'another profile gets its own conversation and New conversation '
      'clears only the current one', (tester) async {
    await openApp(tester);
    // A2 is not used here; connections go A1, B1, A3, B2.
    transport.connections.removeAt(1);

    await connectInServers(tester, 'Lab A');
    await openAssistant(tester);
    await tester.enterText(find.byType(TextField), 'borrador A');
    await leaveAssistant(tester);

    await connectInServers(tester, 'Lab B', disconnectFirst: true);
    await openAssistant(tester);
    expect(draft(tester), isEmpty);
    await send(tester, 'hola B');
    expect(find.text('respuesta de B1'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'borrador B');
    await leaveAssistant(tester);

    await connectInServers(tester, 'Lab A', disconnectFirst: true);
    await openAssistant(tester);
    expect(draft(tester), 'borrador A');
    expect(find.text('respuesta de B1'), findsNothing);
    expect(connections[0].payloads, isEmpty);

    await tester.tap(find.byTooltip('Nueva conversación'));
    await settle(tester);
    expect(draft(tester), isEmpty);
    await leaveAssistant(tester);
    await openAssistant(tester);
    expect(draft(tester), isEmpty, reason: 'cleared for Lab A');
    await leaveAssistant(tester);

    // Lab B kept its own history and draft.
    await connectInServers(tester, 'Lab B', disconnectFirst: true);
    await openAssistant(tester);
    expect(draft(tester), 'borrador B');
    expect(find.text('respuesta de B1'), findsOneWidget);
    expect(transport.opened, ['srv-a', 'srv-b', 'srv-a', 'srv-b']);
    expect(connections[2].payloads, hasLength(1)); // only the explicit send
    expect(connections[4].payloads, isEmpty);
  });
}
