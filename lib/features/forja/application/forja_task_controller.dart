import 'dart:async';

import 'package:flutter/foundation.dart';

import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_live.dart';

class ForjaLogLine {
  const ForjaLogLine(this.level, this.text);

  /// `info`, `tool` or `error`.
  final String level;
  final String text;
}

/// One task as the owner sees it: its state, the agent's log and the actions.
class ForjaTaskController extends ChangeNotifier {
  ForjaTaskController({
    required this.connect,
    required this.taskId,
    this.task,
    this.reloadDelay = const Duration(seconds: 5),
    List<Duration>? retryDelays,
  }) {
    _live = ForjaLive(
      connect: connect,
      taskId: taskId,
      onEvent: _onEvent,
      onRefused: (refused) {
        failure = refused;
        _changed();
      },
      onConnected: (value) {
        connected = value;
        _changed();
      },
      retryDelays: retryDelays ??
          const [
            Duration(seconds: 1),
            Duration(seconds: 3),
            Duration(seconds: 10),
          ],
    );
  }

  /// Lines kept on the phone: enough to follow, without growing forever.
  static const maxLines = 1000;

  final Future<ForjaApi> Function() connect;
  final String taskId;

  /// How long to wait before reading again after a network failure.
  final Duration reloadDelay;
  late final ForjaLive _live;

  ForjaTask? task;
  final lines = <ForjaLogLine>[];
  bool loading = false;

  /// False while the live connection is down and being retried.
  bool connected = true;

  /// A stop or a revert is under way.
  bool acting = false;
  ForjaFailure? failure;
  String? get error => failure?.message;

  int _cursor = 0;
  Timer? _reload;
  bool _visible = true;
  bool _disposed = false;

  /// Reads the task and its log, then follows it while it is active.
  Future<void> load() async {
    if (loading) return;
    loading = true;
    _live.stop();
    _reload?.cancel();
    _changed();
    try {
      final api = await connect();
      // The log first: whatever happens after it arrives through the stream.
      final events = await api.taskEvents(taskId);
      final fresh = await api.task(taskId);
      if (_disposed) return;
      task = fresh;
      lines.clear();
      _cursor = 0;
      for (final event in events) {
        _append(event);
      }
      connected = true;
      failure = null;
      _follow();
    } on ForjaFailure catch (failure) {
      _readFailed(failure);
    } finally {
      loading = false;
      _changed();
    }
  }

  /// The system closes connections in the background, so nothing is kept open
  /// while the app is not visible.
  void setVisible(bool visible) {
    if (_visible == visible) return;
    _visible = visible;
    if (visible) {
      load();
    } else {
      _live.stop();
      _reload?.cancel();
    }
  }

  Future<void> cancel() => _act((api) => api.cancelTask(taskId));

  Future<bool> revert() => _act((api) => api.revertTask(taskId));

  Future<bool> _act(Future<ForjaTask> Function(ForjaApi) action) async {
    if (acting) return false;
    acting = true;
    failure = null;
    _changed();
    try {
      task = await action(await connect());
      return true;
    } on ForjaFailure catch (refused) {
      failure = refused;
      return false;
    } finally {
      acting = false;
      _changed();
    }
  }

  void _follow() {
    if (_disposed || !_visible || !(task?.status.isActive ?? false)) {
      _live.stop();
      return;
    }
    _live.start(_cursor);
  }

  void _append(ForjaEvent event) {
    if (event.id <= _cursor) return;
    _cursor = event.id;
    if (event.type != 'task.log') return;
    lines.add(ForjaLogLine(event.data['level'] as String? ?? 'info',
        event.data['message']?.toString() ?? ''));
    if (lines.length > maxLines) lines.removeAt(0);
  }

  void _onEvent(ForjaEvent event) {
    if (event.id <= _cursor) return;
    _append(event);
    final progress = event.progress;
    if (progress != null) task = task?.withProgress(progress);
    if (event.type == 'task.updated' || event.type == 'task.reverted') {
      _refreshTask();
    }
    _changed();
  }

  Future<void> _refreshTask() async {
    try {
      final fresh = await (await connect()).task(taskId);
      if (_disposed) return;
      task = fresh;
      _follow();
    } on ForjaFailure catch (failure) {
      _readFailed(failure);
    }
    _changed();
  }

  void _readFailed(ForjaFailure read) {
    if (_disposed) return;
    failure = read;
    if (read.kind == ForjaFailureKind.unreachable && _visible) {
      _reload?.cancel();
      _reload = Timer(reloadDelay, load);
    }
  }

  void _changed() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _live.stop();
    _reload?.cancel();
    super.dispose();
  }
}
