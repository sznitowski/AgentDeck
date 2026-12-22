import 'dart:convert';
import 'dart:io';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/panel_sync/application/panel_sync_planner.dart';
import 'package:agentdeck/features/panel_sync/application/panel_sync_service.dart';
import 'package:agentdeck/features/panel_sync/domain/panel_models.dart';
import 'package:agentdeck/features/panel_sync/domain/panel_sync_repositories.dart';
import 'package:agentdeck/features/panel_sync/infrastructure/http_panel_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/panel_fakes.dart';

void main() {
  group('PanelSnapshot', () {
    test('parses the panel contract', () {
      final snapshot = PanelSnapshot.fromJson(snapshotJson());
      expect(snapshot.servers.single.authenticationMethod,
          SshAuthenticationMethod.privateKey);
      expect(snapshot.projects.map((p) => p.preferredAgent), ['claude', null]);
      expect(snapshot.projects.last.environment, Environment.staging);
    });

    test('rejects malformed or inconsistent data as a whole', () {
      for (final mutate in <void Function(Map<String, dynamic>)>[
        (j) => j['schemaVersion'] = 2,
        (j) => (j['servers'] as List).first['port'] = 70000,
        (j) => (j['servers'] as List).first['id'] = '../etc',
        (j) => (j['servers'] as List).first['authMethod'] = 'agent',
        (j) =>
            (j['projects'] as List).first['serverId'] = 'srv_00000000000000ff',
        (j) => (j['projects'] as List).first['path'] = 'relative',
        (j) => (j['projects'] as List).first['name'] = 'a\nb',
      ]) {
        final json = snapshotJson();
        mutate(json);
        expect(() => PanelSnapshot.fromJson(json), throwsFormatException);
      }
    });
  });

  group('PanelSyncService', () {
    test('first import creates profiles without credentials and links them',
        () async {
      final h = Harness();
      final plan = await h.pairAndPreview();
      expect(actions(plan), List.filled(3, PanelChangeAction.create));
      final result = await h.service.apply(plan);
      expect(result.created, 3);
      expect(result.serversMissingCredential, 1);

      final server = h.servers.values.values.single;
      expect(server.credentialId, isEmpty);
      expect(server.environment, Environment.production);
      final api = h.projects.values.values.firstWhere((p) => p.name == 'API');
      expect(api.serverId, server.id);
      expect(api.branch, 'main');
      expect(api.preferredAgentId, 'claude');
      expect(api.environment, Environment.production, reason: 'server default');
      final web = h.projects.values.values.firstWhere((p) => p.name == 'Sitio');
      expect(web.environment, Environment.staging);
      expect(h.links.values, hasLength(3));
      expect(h.connection.value!.lastRevision, 3);
    });

    test('the device token lives only in the credential store', () async {
      final h = Harness();
      await h.pairAndPreview();
      final reference = PanelSyncService.tokenReference(origin);
      expect(utf8.decode(h.credentials.values[reference]!), 'add_secret-token');
      expect(h.connection.value!.origin, origin, reason: 'origin normalized');
      expect(h.client.lastToken, 'add_secret-token');
    });

    test('repeating the import changes nothing and duplicates nothing',
        () async {
      final h = Harness();
      await h.service.apply(await h.pairAndPreview());
      final again = (await h.service.preview()).plan!;
      expect(actions(again), List.filled(3, PanelChangeAction.unchanged));
      expect(again.hasChanges, isFalse);
      final result = await h.service.apply(again);
      expect(result.created + result.updated + result.associated, 0);
      expect(h.servers.values, hasLength(1));
      expect(h.projects.values, hasLength(2));
    });

    test('an existing local profile is associated and keeps its credential',
        () async {
      final h = Harness();
      h.servers.values['mine'] = const ServerProfile(
        id: 'mine',
        name: 'Mi VPS',
        host: 'LAB.example.com',
        username: 'dev',
        credentialId: 'keychain-ref',
        passphraseCredentialId: 'passphrase-ref',
        authenticationMethod: SshAuthenticationMethod.password,
      );
      h.projects.values['p1'] = const ProjectProfile(
        id: 'p1',
        name: 'api local',
        serverId: 'mine',
        workingDirectory: '/home/dev/api/',
        environment: Environment.development,
        executionPolicy: ExecutionPolicy(environment: Environment.development),
        capabilities: {'git'},
      );
      final plan = await h.pairAndPreview();
      expect(plan.servers.single.action, PanelChangeAction.associate);
      expect(plan.servers.single.keepsLocalMethod, isTrue);
      expect(plan.projects.first.action, PanelChangeAction.associate);
      expect(plan.projects.last.action, PanelChangeAction.create);

      final result = await h.service.apply(plan);
      expect(result.associated, 2);
      expect(result.serversMissingCredential, 0);
      final server = h.servers.values['mine']!;
      expect(server.name, 'VPS lab');
      expect(server.credentialId, 'keychain-ref');
      expect(server.passphraseCredentialId, 'passphrase-ref');
      expect(server.authenticationMethod, SshAuthenticationMethod.password);
      final project = h.projects.values['p1']!;
      expect(project.branch, 'main');
      expect(project.capabilities, {'git'});
      expect(h.servers.values, hasLength(1));
      expect(h.projects.values, hasLength(2));
      // Later imports update the same local records.
      h.client.json = snapshotJson(branch: 'release');
      final update = (await h.service.preview()).plan!;
      expect(update.projects.first.action, PanelChangeAction.update);
      expect(update.projects.first.changedFields, ['branch']);
      await h.service.apply(update);
      expect(h.projects.values['p1']!.branch, 'release');
      expect(h.servers.values['mine']!.credentialId, 'keychain-ref');
    });

    test('a declined association imports a separate profile', () async {
      final h = Harness();
      h.servers.values['mine'] = const ServerProfile(
          id: 'mine',
          name: 'Mi VPS',
          host: 'lab.example.com',
          username: 'dev',
          credentialId: 'keychain-ref');
      final plan = await h.pairAndPreview();
      await h.service.apply(plan, declined: {srv});
      expect(h.servers.values, hasLength(2));
      expect(h.servers.values['mine']!.name, 'Mi VPS');
      expect(h.links.values.firstWhere((l) => l.panelId == srv).localId,
          isNot('mine'));
    });

    test('records deleted in the panel are unlinked but kept locally',
        () async {
      final h = Harness();
      await h.service.apply(await h.pairAndPreview());
      h.client.json = snapshotJson(
          withServer: false,
          deletedServers: [srv],
          deletedProjects: [prjApi, prjWeb]);
      final plan = (await h.service.preview()).plan!;
      expect(plan.detachments.map((d) => d.localName),
          containsAll(['VPS lab', 'API', 'Sitio']));
      final result = await h.service.apply(plan);
      expect(result.detached, 3);
      expect(h.servers.values, hasLength(1));
      expect(h.projects.values, hasLength(2));
      expect(h.links.values, isEmpty);
    });

    test('a credential added on the device survives later updates', () async {
      final h = Harness();
      await h.service.apply(await h.pairAndPreview());
      final imported = h.servers.values.values.single;
      // The user configures SSH access in Servers.
      h.servers.values[imported.id] = ServerProfile(
        id: imported.id,
        name: imported.name,
        host: imported.host,
        username: imported.username,
        port: imported.port,
        environment: imported.environment,
        authenticationMethod: SshAuthenticationMethod.privateKey,
        credentialId: 'new-keychain-ref',
      );
      h.client.json = snapshotJson(revision: 4, authMethod: 'password');
      final plan = (await h.service.preview()).plan!;
      expect(plan.servers.single.action, PanelChangeAction.unchanged);
      expect(plan.servers.single.keepsLocalMethod, isTrue);
      await h.service.apply(plan);
      final after = h.servers.values[imported.id]!;
      expect(after.credentialId, 'new-keychain-ref');
      expect(after.authenticationMethod, SshAuthenticationMethod.privateKey);
    });

    test('invalid and reused codes are reported; nothing is stored', () async {
      final h = Harness();
      expect(
          await h.service.pair(origin, 'WRONG-CODE',
              deviceName: 'iPhone', platform: 'ios'),
          PanelCallStatus.invalidCode);
      await h.pairAndPreview();
      await h.service.unlink();
      expect(
          await h.service.pair(origin, 'ABCD-EFGH-IJKL-MNOP',
              deviceName: 'iPhone', platform: 'ios'),
          PanelCallStatus.invalidCode);
      expect(h.credentials.values, isEmpty);
      expect(h.connection.value, isNull);
    });

    test('insecure panel URLs are refused before any request', () async {
      final h = Harness();
      for (final url in [
        'http://panel.example.com',
        'https://panel.example.com/api',
        'ftp://x',
        ''
      ]) {
        expect(
            await h.service.pair(url, 'ABCD-EFGH-IJKL-MNOP',
                deviceName: 'x', platform: 'ios'),
            PanelCallStatus.insecureUrl);
      }
      expect(h.client.validCode, isNotNull, reason: 'no request was made');
    });

    test('a revoked device forgets its token and keeps imported data',
        () async {
      final h = Harness();
      await h.service.apply(await h.pairAndPreview());
      h.client.revoked = true;
      expect((await h.service.preview()).status, PanelCallStatus.unauthorized);
      expect(h.credentials.values, isEmpty);
      expect(await h.service.hasToken(), isFalse);
      expect(h.servers.values, hasLength(1));
    });
  });

  group('HttpPanelClient', () {
    late HttpServer server;
    late String local;

    setUp(() async {
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      local = 'http://127.0.0.1:${server.port}';
    });
    tearDown(() => server.close(force: true));

    test('sends the bearer token and parses the snapshot', () async {
      server.listen((request) {
        expect(request.uri.path, '/api/v1/sync/snapshot');
        expect(request.headers.value('authorization'), 'Bearer add_token');
        request.response
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(snapshotJson()))
          ..close();
      });
      final result = await const HttpPanelClient()
          .snapshot(origin: local, deviceToken: 'add_token');
      expect(result.status, PanelCallStatus.ok);
      expect(result.snapshot!.projects, hasLength(2));
    });

    test('never follows redirects with the token', () async {
      var hits = 0;
      server.listen((request) {
        hits++;
        request.response
          ..statusCode = 302
          ..headers.set('location', '$local/elsewhere')
          ..close();
      });
      final result = await const HttpPanelClient()
          .snapshot(origin: local, deviceToken: 'add_token');
      expect(result.status, PanelCallStatus.rejected);
      expect(hits, 1);
    });

    test('maps pairing answers', () async {
      server.listen((request) async {
        final body = jsonDecode(await utf8.decodeStream(request));
        final ok = body['code'] == 'GOOD';
        request.response
          ..statusCode = ok ? 200 : 401
          ..headers.contentType = ContentType.json
          ..write(jsonEncode(ok
              ? {'deviceId': 'dev_1', 'deviceToken': 'add_x'}
              : {'error': 'invalid_code'}))
          ..close();
      });
      const client = HttpPanelClient();
      final good = await client.pair(
          origin: local, code: 'GOOD', deviceName: 'iPhone', platform: 'ios');
      expect(good.deviceToken, 'add_x');
      final bad = await client.pair(
          origin: local, code: 'BAD', deviceName: 'iPhone', platform: 'ios');
      expect(bad.status, PanelCallStatus.invalidCode);
    });
  });
}
