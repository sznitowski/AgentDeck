// End-to-end: the app's real HTTP client and live updates against a real
// Forja, using its simulated agent (no AI, no cost).
//
// Opt-in because it needs a Forja running. Use a throwaway one, with its own
// data: this creates projects and tasks.
//   AGENTDECK_FORJA_URL=http://localhost:3199 AGENTDECK_FORJA_TOKEN=forja_... \
//   AGENTDECK_FORJA_READ_TOKEN=forja_... flutter test test/forja_e2e_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:agentdeck/features/forja/application/forja_service.dart';
import 'package:agentdeck/features/forja/application/forja_task_controller.dart';
import 'package:agentdeck/features/forja/domain/forja_api.dart';
import 'package:agentdeck/features/forja/domain/forja_diff_files.dart';
import 'package:agentdeck/features/forja/domain/forja_models.dart';
import 'package:agentdeck/features/forja/infrastructure/http_forja_api.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/forja_fakes.dart';

Future<void> _until(bool Function() ready, String what) async {
  final limit = DateTime.now().add(const Duration(seconds: 15));
  while (!ready()) {
    if (DateTime.now().isAfter(limit)) fail('Timed out waiting for $what');
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  final url = Platform.environment['AGENTDECK_FORJA_URL'];
  final token = Platform.environment['AGENTDECK_FORJA_TOKEN'];
  final readToken = Platform.environment['AGENTDECK_FORJA_READ_TOKEN'];

  test('drives a real Forja from configuration to revert', () async {
    final service = ForjaService(
        addresses: MemoryAddress(),
        credentials: MemoryCredentials(),
        connect: (origin, token) => HttpForjaApi(origin: origin, token: token));
    final kind = isA<ForjaFailure>().having((f) => f.kind, 'kind', anything);
    await expectLater(
        service.save(url!, 'forja_equivocado'),
        throwsA(
            kind.having((f) => f.kind, 'kind', ForjaFailureKind.unauthorized)));
    expect(await service.save(url, readToken!), 'read');
    await expectLater(
        (await service.api()).createProject(
            name: 'No',
            description: '',
            kind: 'site',
            source: const ForjaSource.blank()),
        throwsA(
            kind.having((f) => f.kind, 'kind', ForjaFailureKind.forbidden)));
    expect(await service.save(url, token!), 'write');

    final api = await service.api();
    expect(await api.templates(), isNotEmpty);
    final runners = await api.runners();
    expect(runners.map((runner) => runner.id), contains(ForjaRunner.testId));
    final project = await api.createProject(
        name: 'Café ñandú',
        description: 'Prueba de la app',
        kind: 'landing',
        source: const ForjaSource.blank());
    expect((await api.projects()).map((item) => item.id), contains(project.id));

    Future<ForjaTask> ask(String goal, String key) => api.createTask(
        projectId: project.id,
        goal: goal,
        inspiration: '',
        runner: ForjaRunner.testId,
        idempotencyKey: '${project.id}-$key');

    // Follow it live until it ends.
    final task = await ask('Una portada', 'a');
    expect((await ask('Una portada', 'a')).id, task.id);
    final controller =
        ForjaTaskController(connect: service.api, taskId: task.id);
    addTearDown(controller.dispose);
    await controller.load();
    expect(controller.task!.status.isActive, isTrue);
    final before = controller.lines.length;
    await _until(
        () => controller.task!.progress > 0 && controller.lines.length > before,
        'live progress');
    expect(controller.task!.status, ForjaTaskStatus.running);
    await _until(() => controller.task!.status == ForjaTaskStatus.succeeded,
        'the agent to finish');
    expect(controller.error, isNull);
    expect(controller.task!.hasChanges, isTrue);
    expect(controller.lines.map((line) => line.level), contains('tool'));
    final live = controller.lines.map((line) => line.text).toList();
    await controller.load();
    expect(controller.lines.map((line) => line.text), live);

    // The site, the way a web view opens it: without the token.
    expect((await api.startSite(project.id, ForjaTarget.preview)).isRunning,
        isTrue);
    final view = await api.siteView(project.id, ForjaTarget.preview);
    final browser = HttpClient();
    addTearDown(() => browser.close(force: true));
    Future<HttpClientResponse> visit(Uri url, [List<Cookie>? cookies]) async {
      final request = await browser.getUrl(url);
      request.followRedirects = false;
      request.cookies.addAll(cookies ?? const []);
      return request.close();
    }

    final entry = await visit(view);
    expect(entry.statusCode, HttpStatus.found);
    final cookies = entry.cookies;
    await entry.drain<void>();
    final page = await visit(view.resolve('/'), cookies);
    expect(page.statusCode, HttpStatus.ok);
    expect(await page.transform(utf8.decoder).join(), contains('<html'));
    expect((await visit(view)).statusCode, HttpStatus.unauthorized);
    expect(
        (await visit(view.resolve('/'))).statusCode, HttpStatus.unauthorized);
    await expectLater(
        api.startSite(project.id, ForjaTarget.live),
        throwsA(kind.having(
            (f) => f.detail, 'detail', 'Todavía no publicaste nada')));
    expect(
        (await api.stopSite(project.id, ForjaTarget.preview)).state, 'stopped');

    // The throwaway relay has no Apple key, and Forja says so.
    expect(await api.testNotice(), contains('activar-avisos.sh'));

    // Review and go back.
    final files = parseForjaDiff((await api.diff(task.id)).diff);
    expect(files.map((file) => file.filePath), contains('index.html'));
    expect(files.first.additions, greaterThan(0));
    expect(await controller.revert(), isTrue);
    expect(controller.task!.revertedAt, isNotNull);
    expect((await api.task(task.id)).revertedAt, isNotNull);

    // Stop another one halfway.
    final second = await ask('Algo largo', 'b');
    final stopping =
        ForjaTaskController(connect: service.api, taskId: second.id);
    addTearDown(stopping.dispose);
    await stopping.load();
    await _until(() => stopping.lines.isNotEmpty, 'the second task to start');
    await stopping.cancel();
    expect(stopping.error, isNull);
    expect(stopping.task!.status, ForjaTaskStatus.cancelled);
    await stopping.cancel();
    expect(stopping.error, 'La tarea ya terminó');
  },
      skip: url == null || token == null || readToken == null
          ? 'Needs AGENTDECK_FORJA_URL and tokens'
          : false,
      timeout: const Timeout(Duration(seconds: 60)));
}
