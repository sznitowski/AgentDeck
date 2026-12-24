import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:agentdeck/features/forja/application/forja_live.dart';
import 'package:agentdeck/features/forja/application/forja_service.dart';
import 'package:agentdeck/features/forja/application/forja_task_controller.dart';
import 'package:agentdeck/features/forja/domain/forja_api.dart';
import 'package:agentdeck/features/forja/domain/forja_diff_files.dart';
import 'package:agentdeck/features/forja/domain/forja_models.dart';
import 'package:agentdeck/features/forja/infrastructure/http_forja_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/forja_fakes.dart';

const _token = 'forja_secreto';

Matcher failsWith(ForjaFailureKind kind, [Object? detail]) =>
    throwsA(isA<ForjaFailure>()
        .having((failure) => failure.kind, 'kind', kind)
        .having((failure) => failure.detail, 'detail', detail ?? anything));

Future<void> until(bool Function() ready) async {
  for (var i = 0; i < 300 && !ready(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
  expect(ready(), isTrue);
}

ForjaEvent logEvent(int id, String message, {String level = 'info'}) =>
    ForjaEvent(
        id: id,
        type: 'task.log',
        projectId: 'p1',
        taskId: 't1',
        data: {'level': level, 'message': message});

void main() {
  group('HttpForjaApi', () {
    late HttpServer server;
    late HttpForjaApi api;
    late FutureOr<void> Function(HttpRequest request) answer;
    final requests = <HttpRequest>[];

    void json(HttpRequest request, Object? body, [int status = 200]) {
      request.response
        ..statusCode = status
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
      request.response.close();
    }

    setUp(() async {
      requests.clear();
      server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        requests.add(request);
        answer(request);
      });
      api = HttpForjaApi(
          origin: 'http://127.0.0.1:${server.port}',
          token: _token,
          timeout: const Duration(seconds: 2),
          idleTimeout: const Duration(milliseconds: 400));
    });
    tearDown(() => server.close(force: true));

    final task = {
      'id': 't1',
      'projectId': 'p1',
      'goal': 'Algo',
      'runner': 'fake',
      'status': 'queued',
      'progress': 0,
      'summary': null,
      'error': null,
      'hasChanges': false,
      'createdAt': '2026-12-24T12:00:00.000Z',
      'somethingNew': true,
    };

    test('sends the token and the idempotency key, and reads the task',
        () async {
      Json? body;
      answer = (request) async {
        body = jsonDecode(await utf8.decodeStream(request)) as Json;
        json(request, task, 201);
      };
      final created = await api.createTask(
          projectId: 'p1',
          goal: 'Un café con ñ',
          inspiration: '',
          runner: 'fake',
          idempotencyKey: 'clave');
      final request = requests.single;
      expect(request.method, 'POST');
      expect(request.uri.path, '/api/v1/projects/p1/tasks');
      expect(request.headers.value('authorization'), 'Bearer $_token');
      expect(request.headers.value('idempotency-key'), 'clave');
      expect(body!['goal'], 'Un café con ñ');
      expect(created.status, ForjaTaskStatus.queued);
      expect(created.revertedAt, isNull);
    });

    test('explains failures with the words of Forja, never with the token',
        () async {
      Future<void> check(int status, Object? body, ForjaFailureKind kind,
          [String? detail]) async {
        answer = (request) => json(request, body, status);
        await expectLater(api.cancelTask('t1'), failsWith(kind, detail));
      }

      await check(401, {'message': 'x'}, ForjaFailureKind.unauthorized);
      await check(403, {'message': 'El token es de solo lectura'},
          ForjaFailureKind.forbidden, 'El token es de solo lectura');
      await check(404, {'message': 'No existe esa tarea'},
          ForjaFailureKind.notFound, 'No existe esa tarea');
      await check(409, {'message': 'La tarea ya terminó'},
          ForjaFailureKind.rejected, 'La tarea ya terminó');
      await check(
          400,
          {
            'message': ['uno', 'dos']
          },
          ForjaFailureKind.rejected,
          'uno\ndos');
      await check(429, {'message': 'x'}, ForjaFailureKind.rateLimited);
      await check(502, null, ForjaFailureKind.unreachable);
      await check(404, null, ForjaFailureKind.badReply);
      await check(200, 'hola', ForjaFailureKind.badReply);
      await check(200, {'id': 1}, ForjaFailureKind.badReply);
      for (final kind in ForjaFailureKind.values) {
        expect('${ForjaFailure(kind)}${ForjaFailure(kind).message}',
            isNot(contains(_token)));
      }
    });

    test('never follows a redirect, which could carry the token away',
        () async {
      answer = (request) {
        request.response
          ..statusCode = 302
          ..headers.set('location', '/otro');
        request.response.close();
      };
      await expectLater(api.projects(), failsWith(ForjaFailureKind.badReply));
      expect(requests, hasLength(1));
    });

    test('opens a site only on the configured server', () async {
      var url = 'http://127.0.0.1:4110/__forja/view/abc';
      answer = (request) => json(request, {'url': url});
      expect((await api.siteView('p1', ForjaTarget.preview)).toString(), url);
      expect(
          requests.single.uri.path, '/api/v1/projects/p1/sites/preview/view');
      for (url in ['http://otro.example/', 'https://127.0.0.1:4110/']) {
        await expectLater(api.siteView('p1', ForjaTarget.preview),
            failsWith(ForjaFailureKind.rejected));
      }
    });

    test('reports a server that is not there', () async {
      await server.close(force: true);
      await expectLater(
          api.projects(), failsWith(ForjaFailureKind.unreachable));
      await expectLater(api.events(after: 0).toList(),
          failsWith(ForjaFailureKind.unreachable));
    });

    test('reads live events across chunks and skips pings and unknown ones',
        () async {
      answer = (request) async {
        final response = request.response
          ..headers.contentType = ContentType('text', 'event-stream')
          ..bufferOutput = false;
        final text = 'event: ping\ndata: {}\n\n'
            'id: 8\ndata: {"id":8,"type":"task.log","projectId":"p1",'
            '"taskId":"t1","data":{"level":"info","message":"diseño"},'
            '"createdAt":"x"}\n\n'
            'data: no es json\n\n'
            'id: 9\ndata: {"id":9,"type":"algo.nuevo","data":{}}\n\n';
        // One byte at a time: letters with accents get cut in half.
        for (final byte in utf8.encode(text)) {
          response.add([byte]);
          await response.flush();
        }
        await response.close();
      };
      var opened = 0;
      final events = await api
          .events(after: 7, taskId: 't1', onOpen: () => opened++)
          .toList();
      expect(
          requests.single.uri.queryParameters, {'after': '7', 'taskId': 't1'});
      expect(opened, 1);
      expect(events.map((event) => event.id), [8, 9]);
      expect(events.first.data['message'], 'diseño');
    });

    test('a silent connection counts as lost and a refused one as refused',
        () async {
      answer = (request) async {
        request.response
          ..headers.contentType = ContentType('text', 'event-stream')
          ..bufferOutput = false;
        await request.response.flush();
      };
      await expectLater(api.events(after: 0).toList(),
          failsWith(ForjaFailureKind.unreachable));
      answer = (request) => json(request, {'message': 'x'}, 401);
      await expectLater(api.events(after: 0).toList(),
          failsWith(ForjaFailureKind.unauthorized));
    });

    test('cancelling closes the connection right away', () async {
      final closed = Completer<void>();
      answer = (request) async {
        final socket = await request.response.detachSocket(writeHeaders: false);
        socket.write('HTTP/1.1 200 OK\r\n'
            'content-type: text/event-stream\r\n\r\n');
        socket.listen((_) {}, onDone: () {
          socket.destroy();
          closed.complete();
        }, onError: (Object _) {});
      };
      final opened = Completer<void>();
      final subscription =
          api.events(after: 0, onOpen: opened.complete).listen((_) {});
      await opened.future;
      await subscription.cancel();
      await closed.future.timeout(const Duration(milliseconds: 300));
    });
  });

  group('ForjaService', () {
    late FakeForjaApi api;
    late MemoryCredentials credentials;
    late MemoryAddress address;
    late ForjaService service;
    final connections = <(String, String)>[];

    setUp(() {
      connections.clear();
      api = FakeForjaApi();
      credentials = MemoryCredentials();
      address = MemoryAddress();
      service = ForjaService(
          addresses: address,
          credentials: credentials,
          connect: (origin, token) {
            connections.add((origin, token));
            return api;
          });
    });

    test('accepts addresses as people type them, and only safe ones', () {
      const valid = 'https://forja.red.ts.net';
      for (final text in [
        valid,
        ' $valid/ ',
        'forja.red.ts.net',
        '$valid/api/v1/'
      ]) {
        expect(ForjaService.normalizeAddress(text), valid);
      }
      expect(ForjaService.normalizeAddress('http://127.0.0.1:3100'),
          'http://127.0.0.1:3100');
      for (final text in [
        '',
        'http://forja.red.ts.net',
        '$valid/proyectos',
        'https://a@b.com'
      ]) {
        expect(ForjaService.normalizeAddress(text), isNull, reason: text);
      }
    });

    test('keeps the token only in the credential store', () async {
      expect(await service.save(forjaOrigin, ' forja_a '), 'write');
      expect(address.origin, forjaOrigin);
      expect(utf8.decode(credentials.values.values.single), 'forja_a');
      await service.api();
      expect(connections.last, (forjaOrigin, 'forja_a'));
      await service.forget();
      expect(credentials.values, isEmpty);
      await expectLater(
          service.api(), failsWith(ForjaFailureKind.notConfigured));
    });

    test('never sends a saved token to another address', () async {
      await service.save(forjaOrigin, 'forja_a');
      connections.clear();
      const other = 'https://otra.ts.net';
      await expectLater(
          service.save(other, ''), failsWith(ForjaFailureKind.notConfigured));
      expect(connections, isEmpty);
      await service.save(other, 'forja_b');
      expect(
          credentials.values.keys, [ForjaService.credentialReference(other)]);
    });

    test('a refused token replaces nothing; without network it is saved',
        () async {
      await service.save(forjaOrigin, 'forja_a');
      api.failure = const ForjaFailure(ForjaFailureKind.unauthorized);
      await expectLater(service.save(forjaOrigin, 'forja_mala'),
          failsWith(ForjaFailureKind.unauthorized));
      expect(utf8.decode(credentials.values.values.single), 'forja_a');
      api.failure = const ForjaFailure(ForjaFailureKind.unreachable);
      expect(await service.save(forjaOrigin, 'forja_b'), isNull);
      expect(utf8.decode(credentials.values.values.single), 'forja_b');
    });
  });

  group('live', () {
    test('reconnects from the last event and stops when the token is revoked',
        () async {
      final api = FakeForjaApi()..log.add(logEvent(5, 'viejo'));
      final seen = <int>[];
      final states = <bool>[];
      final live = ForjaLive(
          connect: () async => api,
          onEvent: (event) => seen.add(event.id),
          onConnected: states.add,
          retryDelays: const [Duration(milliseconds: 5)]);
      live.start(5);
      await until(() => states.length == 1);
      api.push(logEvent(6, 'a'));
      await until(() => seen.length == 1);
      api.dropStreams();
      api.push(logEvent(7, 'mientras no había red'));
      await until(() => seen.length == 2);
      expect(seen, [6, 7]);
      expect(api.cursors, [5, 6]);
      expect(states, [true, false, true]);

      api.failure = const ForjaFailure(ForjaFailureKind.unauthorized);
      api.dropStreams();
      await until(() => api.cursors.length == 3);
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(api.cursors, hasLength(3));
      expect(states.last, isFalse);
      live.stop();
    });
  });

  group('ForjaTaskController', () {
    late FakeForjaApi api;
    late ForjaTaskController controller;

    setUp(() {
      api = FakeForjaApi()
        ..replaceTask(forjaTask('t1'))
        ..log.addAll([logEvent(1, 'Leyendo'), logEvent(2, 'npm test')]);
      controller = ForjaTaskController(
          connect: () async => api,
          taskId: 't1',
          retryDelays: const [Duration(milliseconds: 5)],
          reloadDelay: const Duration(milliseconds: 5));
      addTearDown(controller.dispose);
    });

    test('shows the log, follows it, and ends when the agent finishes',
        () async {
      await controller.load();
      await until(() => api.openStreams == 1);
      expect(api.cursors, [2]);
      api.push(logEvent(3, 'Listo'));
      api.push(const ForjaEvent(
          id: 4, type: 'task.progress', taskId: 't1', data: {'progress': 80}));
      await until(() => controller.task!.progress == 80);
      expect(controller.lines.map((line) => line.text),
          ['Leyendo', 'npm test', 'Listo']);

      api.replaceTask(
          forjaTask('t1', status: ForjaTaskStatus.succeeded, hasChanges: true));
      api.push(const ForjaEvent(id: 5, type: 'task.updated', taskId: 't1'));
      await until(() => controller.task!.hasChanges);
      await until(() => api.openStreams == 0);
    });

    test('closes in the background and catches up without repeating lines',
        () async {
      await controller.load();
      await until(() => api.openStreams == 1);
      controller.setVisible(false);
      await until(() => api.openStreams == 0);
      api.push(logEvent(3, 'En segundo plano'));
      controller.setVisible(true);
      await until(() => controller.lines.length == 3 && !controller.loading);
      expect(controller.lines.last.text, 'En segundo plano');
    });

    test('learns that the agent finished even if the network fails then',
        () async {
      await controller.load();
      await until(() => api.openStreams == 1);
      api.replaceTask(forjaTask('t1', status: ForjaTaskStatus.succeeded));
      api.failure = const ForjaFailure(ForjaFailureKind.unreachable);
      api.push(const ForjaEvent(id: 5, type: 'task.updated', taskId: 't1'));
      await until(() => controller.error != null);
      api.failure = null;
      await until(() => controller.task!.status == ForjaTaskStatus.succeeded);
      expect(controller.error, isNull);
    });

    test('stops and reverts, and reports what Forja refuses', () async {
      await controller.load();
      await controller.cancel();
      expect(controller.task!.status, ForjaTaskStatus.cancelled);
      expect(await controller.revert(), isTrue);
      expect(controller.task!.revertedAt, isNotNull);
      api.failure =
          const ForjaFailure(ForjaFailureKind.rejected, 'Hay otra tarea');
      expect(await controller.revert(), isFalse);
      expect(controller.error, 'Hay otra tarea');
    });
  });

  test('splits a diff into files', () {
    final files = parseForjaDiff('diff --git a/index.html b/index.html\n'
        'index 1..2 100644\n--- a/index.html\n+++ b/index.html\n'
        '@@ -1,2 +1,2 @@\n uno\n-dos\n+diff --git a/x b/x\n'
        'diff --git a/viejo.css b/viejo.css\ndeleted file mode 100644\n'
        '--- a/viejo.css\n+++ /dev/null\n@@ -1 +0,0 @@\n-a\n'
        'diff --git a/año nuevo.txt b/año nuevo.txt\nnew file mode 100644\n'
        '--- /dev/null\n+++ b/año nuevo.txt\t\n@@ -0,0 +1 @@\n+a\n'
        'diff --git a/foto.png b/foto.png\nnew file mode 100644\n'
        'Binary files /dev/null and b/foto.png differ\n');
    expect(files.map((file) => file.filePath),
        ['index.html', 'viejo.css', 'año nuevo.txt', 'foto.png']);
    expect(files.map((file) => (file.additions, file.deletions)),
        [(1, 1), (0, 1), (1, 0), (0, 0)]);
    expect(parseForjaDiff(''), isEmpty);
  });
}
