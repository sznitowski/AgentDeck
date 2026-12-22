// End-to-end: the app's real HTTP client and sync service against the real
// Python panel, on loopback, with fictitious data.
//
// Opt-in because it starts a Python process:
//   AGENTDECK_PANEL_E2E=1 flutter test test/panel_e2e_test.dart
// Set AGENTDECK_PYTHON to choose the interpreter (default: python3, python).
import 'dart:convert';
import 'dart:io';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/panel_sync/application/panel_sync_planner.dart';
import 'package:agentdeck/features/panel_sync/application/panel_sync_service.dart';
import 'package:agentdeck/features/panel_sync/domain/panel_sync_repositories.dart';
import 'package:agentdeck/features/panel_sync/infrastructure/http_panel_client.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/panel_fakes.dart';

const _password = 'e2e-owner-password-0001';
const _import = {
  'schemaVersion': 1,
  'servers': [
    {
      'key': 'lab',
      'name': 'VPS de laboratorio',
      'host': 'lab.example.com',
      'port': 22,
      'username': 'dev',
      'environment': 'development',
      'authMethod': 'privateKey',
    }
  ],
  'projects': [
    {
      'server': 'lab',
      'name': 'API',
      'path': '/home/dev/api',
      'repositoryUrl': 'https://github.com/example/api.git',
      'branch': 'main',
      'preferredAgent': 'claude',
    },
    {
      'server': 'lab',
      'name': 'Sitio',
      'path': '/home/dev/sitio',
      'repositoryUrl': 'git@github.com:example/sitio.git',
      'branch': 'develop',
    },
  ],
};

class _Owner {
  _Owner(this.origin);
  final String origin;
  String? cookie;

  Future<(int, Map<String, dynamic>)> call(String method, String path,
      [Object? body, bool authenticated = true]) async {
    final client = HttpClient();
    try {
      final request = await client.openUrl(method, Uri.parse('$origin$path'));
      request.headers.set('X-AgentDeck-Panel', '1');
      if (authenticated && cookie != null) {
        request.headers.set(HttpHeaders.cookieHeader, cookie!);
      }
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close();
      final setCookie = response.headers.value(HttpHeaders.setCookieHeader);
      if (setCookie != null) cookie = setCookie.split(';').first;
      final text = await utf8.decodeStream(response);
      return (
        response.statusCode,
        text.isEmpty
            ? <String, dynamic>{}
            : jsonDecode(text) as Map<String, dynamic>
      );
    } finally {
      client.close(force: true);
    }
  }
}

Future<String?> _python() async {
  final preferred = Platform.environment['AGENTDECK_PYTHON'];
  for (final candidate in [
    if (preferred != null) preferred,
    'python3',
    'python'
  ]) {
    try {
      final result = await Process.run(candidate, ['--version']);
      if (result.exitCode == 0) return candidate;
    } on ProcessException {
      continue;
    }
  }
  return null;
}

void main() {
  final enabled = Platform.environment['AGENTDECK_PANEL_E2E'] == '1';

  test('panel → pairing → import → revoke → restore → re-pair, end to end',
      () async {
    final python = await _python();
    expect(python, isNotNull, reason: 'Python 3 is required');
    final temp = await Directory.systemTemp.createTemp('agentdeck_panel_e2e');
    final db = '${temp.path}${Platform.pathSeparator}panel.db';
    final script = 'server${Platform.pathSeparator}agentdeck-panel';
    Process? panel;
    try {
      final setPassword = await Process.start(
          python!, [script, 'set-password', '--db', db, '--password-stdin']);
      setPassword.stdin.writeln(_password);
      await setPassword.stdin.close();
      expect(await setPassword.exitCode, 0);

      final probe = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      final port = probe.port;
      await probe.close();
      final origin = 'http://127.0.0.1:$port';
      final owner = _Owner(origin);
      // Starts the panel on the same origin (also after a restore).
      Future<Process> serve() async {
        final process = await Process.start(
            python, [script, 'serve', '--db', db, '--port', '$port']);
        // The panel logs every request; keep its pipes from filling up.
        process.stdout.listen((_) {});
        process.stderr.listen((_) {});
        for (var i = 0;; i++) {
          try {
            final (status, _) = await owner.call('GET', '/api/v1/health');
            if (status == 200) return process;
          } on SocketException {
            if (i > 50) rethrow;
            await Future<void>.delayed(const Duration(milliseconds: 200));
          }
        }
      }

      panel = await serve();

      // Unauthorised access is refused.
      expect((await owner.call('GET', '/api/v1/servers', null, false)).$1, 401);
      expect(
          (await owner.call('POST', '/api/v1/session', {'password': 'no'})).$1,
          401);

      // 1. The owner logs in and loads one server and two projects via JSON.
      expect(
          (await owner.call('POST', '/api/v1/session', {'password': _password}))
              .$1,
          200);
      final (previewStatus, preview) =
          await owner.call('POST', '/api/v1/import/preview', _import);
      expect(previewStatus, 200);
      expect(preview['valid'], isTrue);
      expect(
          (await owner.call('POST', '/api/v1/import/apply', _import)).$1, 200);
      final (_, repeated) =
          await owner.call('POST', '/api/v1/import/apply', _import);
      expect([
        for (final e in [...repeated['servers'], ...repeated['projects']])
          e['action']
      ], [
        'unchanged',
        'unchanged',
        'unchanged'
      ]);

      // 2. A one-time code pairs the phone.
      final (_, code) = await owner.call('POST', '/api/v1/pairing-codes');
      final h = Harness();
      final service = PanelSyncService(
        client: const HttpPanelClient(),
        credentials: h.credentials,
        connections: h.connection,
        links: h.links,
        servers: h.servers,
        projects: h.projects,
      );
      expect(
          await service.pair(origin, code['code'] as String,
              deviceName: 'iPhone E2E', platform: 'ios'),
          PanelCallStatus.ok);
      // Reusing the code fails.
      expect(
          await PanelSyncService(
            client: const HttpPanelClient(),
            credentials: MemoryCredentials(),
            connections: MemoryConnection(),
            links: MemoryLinks(),
            servers: MemoryServers(),
            projects: MemoryProjects(),
          ).pair(origin, code['code'] as String,
              deviceName: 'Otro', platform: 'ios'),
          PanelCallStatus.invalidCode);

      // 3. The phone previews, confirms and finds the records.
      final first = await service.preview();
      expect(first.status, PanelCallStatus.ok);
      expect(actions(first.plan!), List.filled(3, PanelChangeAction.create));
      final result = await service.apply(first.plan!);
      expect(result.created, 3);
      expect(result.serversMissingCredential, 1);
      final server = h.servers.values.values.single;
      expect(server.credentialId, isEmpty);
      expect(server.authenticationMethod, SshAuthenticationMethod.privateKey);
      final api = h.projects.values.values.firstWhere((p) => p.name == 'API');
      expect(api.preferredAgentId, 'claude');
      expect(api.branch, 'main');
      expect(api.repository, 'https://github.com/example/api.git');

      // 4. Repeating changes nothing.
      final again = await service.preview();
      expect(again.plan!.hasChanges, isFalse);

      // The user adds an SSH credential on the phone, then the owner edits a
      // project in the panel: the update keeps the local credential.
      h.servers.values[server.id] = ServerProfile(
        id: server.id,
        name: server.name,
        host: server.host,
        username: server.username,
        port: server.port,
        environment: server.environment,
        authenticationMethod: server.authenticationMethod,
        credentialId: 'keychain-ref-e2e',
      );
      final (_, projects) = await owner.call('GET', '/api/v1/projects');
      final remoteApi = (projects['projects'] as List)
          .cast<Map<String, dynamic>>()
          .firstWhere((p) => p['name'] == 'API');
      final edited = Map<String, dynamic>.of(remoteApi)
        ..remove('id')
        ..remove('updatedAt')
        ..['branch'] = 'feature/panel';
      expect(
          (await owner.call(
                  'PUT', '/api/v1/projects/${remoteApi['id']}', edited))
              .$1,
          200);
      final update = await service.preview();
      final apiChange =
          update.plan!.projects.firstWhere((c) => c.panel.name == 'API');
      expect(apiChange.action, PanelChangeAction.update);
      expect(apiChange.changedFields, ['branch']);
      await service.apply(update.plan!);
      expect(h.projects.values[api.id]!.branch, 'feature/panel');
      expect(h.servers.values[server.id]!.credentialId, 'keychain-ref-e2e');
      expect(h.servers.values, hasLength(1));
      expect(h.projects.values, hasLength(2));

      // The operator backs up the panel database while it serves.
      final backup = '${temp.path}${Platform.pathSeparator}panel-backup.db';
      final backupRun = await Process.run(
          python, [script, 'backup', '--db', db, '--out', backup]);
      expect(backupRun.exitCode, 0, reason: '${backupRun.stderr}');

      // Revoking the device in the panel stops sync; the phone keeps its data.
      final tokenRef = PanelSyncService.tokenReference(origin);
      final revokedToken = utf8.decode((await h.credentials.get(tokenRef))!);
      final (_, devices) = await owner.call('GET', '/api/v1/devices');
      final deviceId = (devices['devices'] as List).single['id'];
      expect((await owner.call('DELETE', '/api/v1/devices/$deviceId')).$1, 200);
      expect((await service.preview()).status, PanelCallStatus.unauthorized);
      expect(await h.credentials.get(tokenRef), isNull,
          reason: 'the revoked token is deleted from the Keychain');
      expect((await service.preview()).status, PanelCallStatus.unauthorized,
          reason: 'a second attempt cannot sync either');
      expect(
          (await const HttpPanelClient()
                  .snapshot(origin: origin, deviceToken: revokedToken))
              .status,
          PanelCallStatus.unauthorized);
      expect(h.servers.values, hasLength(1), reason: 'local data is kept');
      expect(h.servers.values[server.id]!.credentialId, 'keychain-ref-e2e');
      expect(h.projects.values, hasLength(2));
      expect(h.projects.values[api.id]!.branch, 'feature/panel');

      // Restoring the older backup never revives the revoked device.
      panel.kill();
      await panel.exitCode;
      final restore = await Process.run(
          python, [script, 'restore', '--db', db, '--from', backup]);
      expect(restore.exitCode, 0, reason: '${restore.stderr}');
      expect(jsonDecode(restore.stdout as String)['carriedRevocations'], 1);
      panel = await serve();
      expect(
          (await const HttpPanelClient()
                  .snapshot(origin: origin, deviceToken: revokedToken))
              .status,
          PanelCallStatus.unauthorized);
      expect((await owner.call('GET', '/api/v1/servers')).$1, 401,
          reason: 'the restore closes owner sessions');
      expect(
          (await owner.call('POST', '/api/v1/session', {'password': _password}))
              .$1,
          200);

      // Pairing again with a new code finds the same records: nothing is
      // imported twice and the SSH credential stays on the phone.
      final (_, newCode) = await owner.call('POST', '/api/v1/pairing-codes');
      expect(
          await service.pair(origin, newCode['code'] as String,
              deviceName: 'iPhone E2E', platform: 'ios'),
          PanelCallStatus.ok);
      final repaired = await service.preview();
      expect(repaired.status, PanelCallStatus.ok);
      expect(repaired.plan!.hasChanges, isFalse);
      expect(h.servers.values, hasLength(1));
      expect(h.projects.values, hasLength(2));
      expect(h.servers.values[server.id]!.credentialId, 'keychain-ref-e2e');
    } finally {
      panel?.kill();
      await panel?.exitCode;
      await temp.delete(recursive: true);
    }
  },
      skip: enabled
          ? false
          : 'set AGENTDECK_PANEL_E2E=1 to run against the Python panel',
      timeout: const Timeout(Duration(minutes: 2)));
}
