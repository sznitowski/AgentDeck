// Shared fakes for the Forja section. Values are fictitious.

import 'dart:async';

import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/forja/application/forja_service.dart';
import 'package:agentdeck/features/forja/domain/forja_address_repository.dart';
import 'package:agentdeck/features/forja/domain/forja_api.dart';
import 'package:agentdeck/features/forja/domain/forja_models.dart';

const forjaOrigin = 'https://forja.red-prueba.ts.net';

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

class MemoryAddress implements ForjaAddressRepository {
  MemoryAddress([this.origin]);
  String? origin;
  @override
  Future<String?> get() async => origin;
  @override
  Future<void> set(String? value) async => origin = value;
  @override
  Future<void> readCheck() async {}
}

ForjaTask forjaTask(
  String id, {
  ForjaTaskStatus status = ForjaTaskStatus.running,
  String goal = 'Una landing para un café',
  int progress = 0,
  bool hasChanges = false,
  String? summary,
  String? error,
  DateTime? revertedAt,
}) =>
    ForjaTask(
      id: id,
      projectId: 'p1',
      goal: goal,
      runner: 'claude-code',
      status: status,
      createdAt: DateTime.utc(2026, 12, 24, 12),
      progress: progress,
      summary: summary,
      error: error,
      hasChanges: hasChanges,
      revertedAt: revertedAt,
    );

/// A Forja in memory. [push] plays what the server would send live.
class FakeForjaApi implements ForjaApi {
  final projectList = <ForjaProject>[
    const ForjaProject(id: 'p1', name: 'Café Aurora', kind: 'landing'),
  ];
  final taskList = <ForjaTask>[];
  final log = <ForjaEvent>[];
  final calls = <String>[];
  final keys = <String>[];
  final cursors = <int>[];
  ForjaSource? createdFrom;
  String? createdKind;
  String diffText = '';
  String tokenScope = 'write';

  /// Thrown by every call while set.
  ForjaFailure? failure;

  final _streams = <StreamController<ForjaEvent>>[];
  int get openStreams => _streams.where((item) => item.hasListener).length;

  void push(ForjaEvent event) {
    log.add(event);
    for (final stream in _streams.toList()) {
      if (stream.hasListener) stream.add(event);
    }
  }

  void dropStreams() {
    for (final stream in _streams.toList()) {
      stream.close();
    }
    _streams.clear();
  }

  void replaceTask(ForjaTask task) {
    taskList.removeWhere((item) => item.id == task.id);
    taskList.insert(0, task);
  }

  Future<T> _answer<T>(String call, T Function() value) async {
    calls.add(call);
    if (failure case final failure?) throw failure;
    return value();
  }

  @override
  Future<String> scope() => _answer('scope', () => tokenScope);
  @override
  Future<int> lastEventId() =>
      _answer('lastEventId', () => log.isEmpty ? 0 : log.last.id);
  @override
  Future<List<ForjaProject>> projects() =>
      _answer('projects', () => [...projectList]);
  @override
  Future<ForjaProject> createProject({
    required String name,
    required String description,
    required String kind,
    required ForjaSource source,
  }) =>
      _answer('createProject', () {
        createdFrom = source;
        createdKind = kind;
        final project = ForjaProject(
            id: 'p${projectList.length + 1}', name: name, kind: kind);
        projectList.add(project);
        return project;
      });
  @override
  Future<List<ForjaTemplate>> templates() => _answer(
      'templates',
      () => const [
            ForjaTemplate(id: 'app', name: 'Aplicación', kind: 'app'),
            ForjaTemplate(id: 'landing', name: 'Landing', kind: 'landing'),
          ]);
  @override
  Future<List<ForjaRunner>> runners() => _answer(
      'runners',
      () => const [
            ForjaRunner(id: 'fake', name: 'De prueba'),
            ForjaRunner(id: 'claude-code', name: 'Claude Code'),
          ]);
  @override
  Future<List<ForjaTask>> tasks({String? projectId, ForjaTaskStatus? status}) =>
      _answer(
          'tasks',
          () => [
                for (final task in taskList)
                  if ((projectId == null || task.projectId == projectId) &&
                      (status == null || task.status == status))
                    task
              ]);
  @override
  Future<ForjaTask> task(String id) =>
      _answer('task', () => taskList.firstWhere((task) => task.id == id));
  @override
  Future<ForjaTask> createTask({
    required String projectId,
    required String goal,
    required String inspiration,
    required String runner,
    required String idempotencyKey,
  }) {
    keys.add(idempotencyKey);
    return _answer('createTask:$runner', () {
      final task = forjaTask('t1', goal: goal, status: ForjaTaskStatus.running);
      replaceTask(task);
      return task;
    });
  }

  @override
  Future<ForjaTask> cancelTask(String id) => _answer('cancel', () {
        final task = forjaTask(id, status: ForjaTaskStatus.cancelled);
        replaceTask(task);
        return task;
      });
  @override
  Future<ForjaDiff> diff(String taskId) =>
      _answer('diff', () => ForjaDiff(diff: diffText));
  @override
  Future<ForjaTask> revertTask(String id) => _answer('revert', () {
        final task = forjaTask(id,
            status: ForjaTaskStatus.succeeded,
            hasChanges: true,
            revertedAt: DateTime.utc(2026, 12, 24, 13));
        replaceTask(task);
        return task;
      });
  ForjaSite site = const ForjaSite(state: 'running');
  String? noticeProblem;

  @override
  Future<ForjaSite> startSite(String projectId, ForjaTarget target) =>
      _answer('start:${target.name}', () => site);
  @override
  Future<ForjaSite> stopSite(String projectId, ForjaTarget target) =>
      _answer('stop:${target.name}', () => const ForjaSite(state: 'stopped'));
  @override
  Future<Uri> siteView(String projectId, ForjaTarget target) => _answer(
      'view:${target.name}',
      () => Uri.parse('$forjaOrigin:4444/__forja/view/un-solo-uso'));
  @override
  Future<String?> testNotice() => _answer('testNotice', () => noticeProblem);

  @override
  Future<List<ForjaEvent>> taskEvents(String taskId) => _answer(
      'taskEvents', () => [...log.where((event) => event.taskId == taskId)]);

  @override
  Stream<ForjaEvent> events({
    required int after,
    String? projectId,
    String? taskId,
    void Function()? onOpen,
  }) {
    cursors.add(after);
    late final StreamController<ForjaEvent> controller;
    controller = StreamController<ForjaEvent>(onListen: () {
      if (failure case final failure?) {
        controller.addError(failure);
        controller.close();
        return;
      }
      onOpen?.call();
      log.where((event) => event.id > after).forEach(controller.add);
    });
    _streams.add(controller);
    return controller.stream;
  }
}

ForjaService forjaService(FakeForjaApi api, {bool configured = true}) {
  final credentials = MemoryCredentials();
  if (configured) {
    credentials.values[ForjaService.credentialReference(forjaOrigin)] =
        'forja_prueba'.codeUnits;
  }
  return ForjaService(
    addresses: MemoryAddress(configured ? forjaOrigin : null),
    credentials: credentials,
    connect: (_, __) => api,
  );
}
