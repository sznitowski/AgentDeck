import 'dart:async';

import '../domain/forja_api.dart';
import '../domain/forja_models.dart';

/// Follows Forja's events and reconnects from the last one seen, so nothing is
/// lost when the phone changes networks or the app returns from the background.
class ForjaLive {
  ForjaLive({
    required this.connect,
    required this.onEvent,
    this.onConnected,
    this.onRefused,
    this.projectId,
    this.taskId,
    this.retryDelays = const [
      Duration(seconds: 1),
      Duration(seconds: 3),
      Duration(seconds: 10),
    ],
  });

  final Future<ForjaApi> Function() connect;
  final void Function(ForjaEvent event) onEvent;

  /// Called when the connection opens and when it is lost.
  final void Function(bool connected)? onConnected;

  /// Called when Forja stops accepting the token: it does not try again.
  final void Function(ForjaFailure failure)? onRefused;
  final String? projectId;
  final String? taskId;
  final List<Duration> retryDelays;

  StreamSubscription<ForjaEvent>? _events;
  Timer? _timer;
  int _cursor = 0;
  int _failures = 0;
  bool _wanted = false;

  /// Changes on every stop, so late answers of an old connection are ignored.
  int _run = 0;

  /// Follows what comes after the event [cursor]. Does nothing if it is
  /// already following.
  void start(int cursor) {
    if (_wanted) return;
    _wanted = true;
    _cursor = cursor;
    _failures = 0;
    unawaited(_open());
  }

  void stop() {
    _wanted = false;
    _run++;
    _timer?.cancel();
    unawaited(_events?.cancel());
    _events = null;
  }

  Future<void> _open() async {
    final run = _run;
    try {
      final api = await connect();
      if (run != _run) return;
      _events = api
          .events(
              after: _cursor,
              projectId: projectId,
              taskId: taskId,
              onOpen: () {
                if (run != _run) return;
                _failures = 0;
                onConnected?.call(true);
              })
          .listen((event) {
        if (run != _run || event.id <= _cursor) return;
        _cursor = event.id;
        onEvent(event);
      }, onError: (Object error) {
        if (run == _run) _retry(error);
      }, onDone: () {
        if (run == _run) _retry(null);
      }, cancelOnError: true);
    } catch (error) {
      if (run == _run) _retry(error);
    }
  }

  void _retry(Object? error) {
    _timer?.cancel();
    unawaited(_events?.cancel());
    _events = null;
    onConnected?.call(false);
    // Insisting does not fix a token that was revoked.
    if (error is ForjaFailure &&
        (error.kind == ForjaFailureKind.unauthorized ||
            error.kind == ForjaFailureKind.notConfigured)) {
      stop();
      onRefused?.call(error);
      return;
    }
    final delay = retryDelays[_failures.clamp(0, retryDelays.length - 1)];
    _failures++;
    _timer = Timer(delay, () => unawaited(_open()));
  }
}
