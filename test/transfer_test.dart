import 'dart:convert';

import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/projects/domain/project_profile_repository.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:agentdeck/features/transfer/application/transfer_crypto.dart';
import 'package:agentdeck/features/transfer/application/transfer_service.dart';
import 'package:agentdeck/features/transfer/domain/transfer_models.dart';
import 'package:flutter_test/flutter_test.dart';

const fastKdf = TransferKdf(log2N: 10, r: 8, p: 1);
const fingerprint = 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA';
const otherFingerprint = 'SHA256:BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB';
const privateKey = '-----BEGIN OPENSSH PRIVATE KEY-----\n'
    'b3BlbnNzaC1rZXktdjEAAAAACmFlczI1Ni1jdHIAAAAGYmNyeXB0\n'
    '-----END OPENSSH PRIVATE KEY-----\n';

class MemoryServers implements ServerProfileRepository {
  final Map<String, ServerProfile> items = {};
  @override
  Future<List<ServerProfile>> all() async => items.values.toList();
  @override
  Future<ServerProfile?> find(String id) async => items[id];
  @override
  Future<void> save(ServerProfile profile) async => items[profile.id] = profile;
  @override
  Future<void> delete(String id) async => items.remove(id);
}

class MemoryProjects implements ProjectProfileRepository {
  final Map<String, ProjectProfile> items = {};
  @override
  Future<List<ProjectProfile>> all() async => items.values.toList();
  @override
  Future<ProjectProfile?> find(String id) async => items[id];
  @override
  Future<List<ProjectProfile>> findByServer(String serverId) async =>
      items.values.where((project) => project.serverId == serverId).toList();
  @override
  Future<void> save(ProjectProfile profile) async =>
      items[profile.id] = profile;
  @override
  Future<void> delete(String id) async => items.remove(id);
}

class MemoryCredentials implements SecureCredentialStore {
  final Map<String, List<int>> items = {};
  @override
  Future<void> put(String reference, List<int> secret) async =>
      items[reference] = secret;
  @override
  Future<List<int>?> get(String reference) async => items[reference];
  @override
  Future<void> delete(String reference) async => items.remove(reference);
  String? text(String reference) =>
      items[reference] == null ? null : utf8.decode(items[reference]!);
}

class MemoryHosts implements KnownHostRepository {
  final Map<String, KnownHost> items = {};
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

class Call {
  Call(this.arguments, [this.input]);
  final List<String> arguments;
  final String? input;
}

class FakeConnection implements SshConnectionService {
  @override
  String? connectedProfileId = 'srv';
  @override
  ConnectionState state = ConnectionState.connected;
  final calls = <Call>[];
  RemoteCommandResult Function(Call call) respond =
      (_) => const RemoteCommandResult(0, '', '');

  @override
  Future<RemoteCommandResult> runRemoteCommand(List<String> arguments,
      {Duration timeout = const Duration(seconds: 10)}) async {
    final call = Call(arguments);
    calls.add(call);
    return respond(call);
  }

  @override
  Future<RemoteCommandResult> runRemoteCommandWithInput(
      List<String> arguments, List<int> input,
      {Duration timeout = const Duration(seconds: 10)}) async {
    final call = Call(arguments, utf8.decode(input));
    calls.add(call);
    return respond(call);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class Device {
  Device({DateTime? now, this.connection})
      : now = now ?? DateTime.utc(2026, 12, 23, 12);
  final servers = MemoryServers();
  final projects = MemoryProjects();
  final credentials = MemoryCredentials();
  final hosts = MemoryHosts();
  final SshConnectionService? connection;
  DateTime now;
  var _next = 0;

  late final service = TransferService(
    servers: servers,
    projects: projects,
    credentials: credentials,
    knownHosts: hosts,
    connection: connection,
    kdf: fastKdf,
    clock: () => now,
    newId: () => 'id${(_next++).toString().padLeft(4, '0')}'.padRight(32, '0'),
  );
}

ProjectProfile project(String id, String serverId, String path,
        {String name = 'forja-back'}) =>
    ProjectProfile(
      id: id,
      name: name,
      serverId: serverId,
      workingDirectory: path,
      environment: Environment.development,
      executionPolicy:
          const ExecutionPolicy(environment: Environment.development),
      repository: 'git@github.com:me/$name.git',
      preferredAgentId: 'claude',
    );

/// The Windows app as the owner left it: the VPS with a private key and a
/// passphrase, its verified host key, and two projects.
Device windowsDevice() {
  final device = Device();
  device.servers.items['pc-srv'] = const ServerProfile(
    id: 'pc-srv',
    name: 'VPS forja',
    host: 'vps.example.net',
    username: 'dev',
    credentialId: 'pc-cred',
    passphraseCredentialId: 'pc-pass',
    authenticationMethod: SshAuthenticationMethod.privateKey,
  );
  device.credentials.items['pc-cred'] = utf8.encode(privateKey);
  device.credentials.items['pc-pass'] = utf8.encode('frase secreta');
  device.hosts.items['vps.example.net:22'] = KnownHost(
    hostname: 'vps.example.net',
    port: 22,
    identity: HostIdentity('ssh-ed25519', fingerprint),
    firstSeenAt: DateTime.utc(2026, 12, 1),
    lastSeenAt: DateTime.utc(2026, 12, 22),
  );
  device.projects.items['pc-p1'] =
      project('pc-p1', 'pc-srv', '/home/dev/repos/forja-back');
  device.projects.items['pc-p2'] = project(
      'pc-p2', 'pc-srv', '/home/dev/repos/forja-front',
      name: 'forja-front');
  return device;
}

void main() {
  group('transfer code and encryption', () {
    test('codes have 16 base32 characters in four groups', () {
      final code = newTransferCode();
      expect(
          code,
          matches(
              RegExp(r'^([0-9A-HJKMNP-TV-Z]{4}-){3}[0-9A-HJKMNP-TV-Z]{4}$')));
      expect(normalizeTransferCode(code), code.replaceAll('-', ''));
      expect(
          normalizeTransferCode(' k7qm 2xpa-9trd wc4f '), 'K7QM2XPA9TRDWC4F');
      expect(normalizeTransferCode('KOQM-2XPA-9TRD-WC4I'), 'K0QM2XPA9TRDWC41');
      expect(normalizeTransferCode('K7QM-2XPA-9TRD'), isNull);
      expect(normalizeTransferCode('K7QM-2XPA-9TRD-WC4U'), isNull);
    });

    test('a package opens only with its code, also with line breaks', () {
      const code = 'K7QM-2XPA-9TRD-WC4F';
      final package = sealTransfer('{"hola":"ñandú"}', code, kdf: fastKdf);
      expect(package, startsWith(transferPackagePrefix));
      expect(package.contains('ñandú'), isFalse);
      final wrapped =
          '${package.substring(0, 30)}\n  ${package.substring(30)}\n';
      expect(openTransfer(wrapped, 'k7qm2xpa9trdwc4f'), '{"hola":"ñandú"}');
      expect(
          () => openTransfer(package, 'K7QM-2XPA-9TRD-WC4G'),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.wrongCode)));
    });

    test('an altered package is refused', () {
      const code = 'K7QM-2XPA-9TRD-WC4F';
      final package = sealTransfer('{"a":1}', code, kdf: fastKdf);
      final body = package.substring(transferPackagePrefix.length);
      final flipped = body.substring(0, body.length - 3) +
          (body[body.length - 3] == 'A' ? 'B' : 'A') +
          body.substring(body.length - 2);
      expect(
          () => openTransfer('$transferPackagePrefix$flipped', code),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.wrongCode)));
      expect(
          () => openTransfer('hola', code),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.malformed)));
    });
  });

  group('bundle validation', () {
    Map<String, Object?> bundleJson() => {
          'version': transferFormatVersion,
          'createdAt': '2026-12-23T12:00:00Z',
          'expiresAt': '2026-12-23T12:30:00Z',
          'device': 'Windows',
          'servers': [
            {
              'id': 's1',
              'name': 'VPS',
              'host': 'vps.example.net',
              'port': 22,
              'username': 'dev',
              'environment': 'development',
              'method': 'password',
              'secret': 'clave',
            }
          ],
          'projects': [
            {
              'id': 'p1',
              'name': 'forja-back',
              'serverId': 's1',
              'workingDirectory': '/home/dev/repos/forja-back',
              'environment': 'development',
              'repository': 'https://user:token@github.com/me/forja-back.git',
            }
          ],
        };

    test('a valid bundle parses and repository URLs lose credentials', () {
      final bundle = TransferBundle.fromJson(bundleJson());
      expect(bundle.servers.single.secret, 'clave');
      expect(bundle.projects.single.repository,
          'https://github.com/me/forja-back.git');
    });

    test('damaged fields are refused', () {
      void expectMalformed(void Function(Map<String, Object?> json) change) {
        final json = bundleJson();
        change(json);
        expect(
            () => TransferBundle.fromJson(json),
            throwsA(isA<TransferFailure>()
                .having((f) => f.kind, 'kind', TransferFailureKind.malformed)));
      }

      Map<String, Object?> server(Map<String, Object?> json) =>
          (json['servers'] as List).first as Map<String, Object?>;
      Map<String, Object?> firstProject(Map<String, Object?> json) =>
          (json['projects'] as List).first as Map<String, Object?>;

      expectMalformed((json) => server(json)['host'] = 'vps; rm -rf ~');
      expectMalformed((json) => server(json)['port'] = 70000);
      expectMalformed((json) => server(json)['username'] = 'dev\nroot');
      expectMalformed((json) => server(json)['passphrase'] = 'x');
      expectMalformed(
          (json) => firstProject(json)['workingDirectory'] = 'repos/forja');
      expectMalformed(
          (json) => firstProject(json)['workingDirectory'] = '/home/../etc');
      expectMalformed((json) => firstProject(json)['serverId'] = 's9');
      expect(
          () => TransferBundle.fromJson(bundleJson()..['version'] = 2),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.unsupported)));
    });
  });

  group('TransferService', () {
    test('the PC passes servers, secrets, host keys and projects to the phone',
        () async {
      final pc = windowsDevice();
      final package = await pc.service.prepare(device: 'Windows');
      expect(package.bundle.servers.single.id, 's1');
      expect(package.text.contains('frase secreta'), isFalse);
      expect(package.text.contains('vps.example.net'), isFalse);

      // The phone already had the server with a password and one project.
      final phone = Device();
      phone.servers.items['ph-srv'] = const ServerProfile(
        id: 'ph-srv',
        name: 'Mi VPS',
        host: 'VPS.example.net',
        username: 'dev',
        credentialId: 'ph-old',
      );
      phone.credentials.items['ph-old'] = utf8.encode('vieja');
      phone.projects.items['ph-p1'] =
          project('ph-p1', 'ph-srv', '/home/dev/repos/forja-back/');

      final bundle = await phone.service.open(package.text, package.code);
      final plan = await phone.service.plan(bundle);
      expect(plan.servers.single.change, TransferChange.update);
      expect(plan.servers.single.host, HostTrustChange.add);
      expect(plan.projects.map((item) => item.change),
          [TransferChange.update, TransferChange.add]);

      final result = await phone.service.apply(plan);
      expect(result.serversUpdated, 1);
      expect(result.projectsUpdated, 1);
      expect(result.projectsAdded, 1);
      expect(result.hostsTrusted, 1);

      final server = phone.servers.items['ph-srv']!;
      expect(phone.servers.items, hasLength(1));
      expect(server.name, 'VPS forja');
      expect(server.authenticationMethod, SshAuthenticationMethod.privateKey);
      expect(phone.credentials.text(server.credentialId), privateKey);
      expect(phone.credentials.text(server.passphraseCredentialId!),
          'frase secreta');
      expect(phone.credentials.items.containsKey('ph-old'), isFalse);
      expect(phone.hosts.items['vps.example.net:22']!.identity.fingerprint,
          fingerprint);
      expect(phone.projects.items, hasLength(2));
      expect(phone.projects.items.values.map((p) => p.serverId).toSet(),
          {'ph-srv'});
    });

    test('a different trusted host key is never replaced', () async {
      final pc = windowsDevice();
      final package = await pc.service.prepare(device: 'Windows');
      final phone = Device();
      phone.hosts.items['vps.example.net:22'] = KnownHost(
        hostname: 'vps.example.net',
        port: 22,
        identity: HostIdentity('ssh-ed25519', otherFingerprint),
        firstSeenAt: DateTime.utc(2026, 12, 1),
        lastSeenAt: DateTime.utc(2026, 12, 1),
      );
      final plan = await phone.service
          .plan(await phone.service.open(package.text, package.code));
      expect(plan.servers.single.host, HostTrustChange.conflict);
      final result = await phone.service.apply(plan);
      expect(result.hostConflicts, 1);
      expect(result.serversAdded, 1);
      expect(phone.hosts.items['vps.example.net:22']!.identity.fingerprint,
          otherFingerprint);
    });

    test('an expired package is refused', () async {
      final pc = windowsDevice();
      final package = await pc.service.prepare(device: 'Windows');
      final phone = Device(now: DateTime.utc(2026, 12, 23, 12, 31));
      await expectLater(
          phone.service.open(package.text, package.code),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.expired)));
    });

    test('a device without servers has nothing to pass', () async {
      await expectLater(
          Device().service.prepare(device: 'Windows'),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.empty)));
    });
  });

  group('server mailbox', () {
    test('leaves the package private, without the code', () async {
      final connection = FakeConnection();
      final device = Device(connection: connection);
      final name = await device.service.leaveOnServer('AGENTDECK1.abc');
      expect(name, matches(transferMailboxName));
      final call = connection.calls.single;
      expect(call.arguments.sublist(0, 2), ['sh', '-c']);
      expect(call.arguments[2], contains('umask 077'));
      expect(call.arguments.last, name);
      expect(call.input, 'AGENTDECK1.abc');
    });

    test('finds the newest valid package and reads only valid names', () async {
      final connection = FakeConnection()
        ..respond = (call) => const RemoteCommandResult(
            0,
            'agentdeck-20261223T110000Z-0a1b2c3d.txt\n'
                'agentdeck-20261223T120000Z-ffffffff.txt\n'
                'notas.txt\n'
                'agentdeck-../../x.txt\n',
            '');
      final device = Device(connection: connection);
      expect(await device.service.newestOnServer(),
          'agentdeck-20261223T120000Z-ffffffff.txt');
      connection.calls.clear();
      await expectLater(
          device.service.readFromServer('../.ssh/id_ed25519'),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.notFound)));
      expect(connection.calls, isEmpty);
    });

    test('without a connection nothing is sent', () async {
      final connection = FakeConnection()..connectedProfileId = null;
      final device = Device(connection: connection);
      await expectLater(
          device.service.leaveOnServer('AGENTDECK1.abc'),
          throwsA(isA<TransferFailure>()
              .having((f) => f.kind, 'kind', TransferFailureKind.noServer)));
      expect(connection.calls, isEmpty);
    });
  });
}
