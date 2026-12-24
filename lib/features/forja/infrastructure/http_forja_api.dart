import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../domain/forja_api.dart';
import '../domain/forja_models.dart';

/// [ForjaApi] over HTTPS (plain HTTP only for loopback, enforced by whoever
/// builds [origin] with `RelayUrlPolicy`).
///
/// Same transport rules as the relay and panel clients: redirects are never
/// followed (they could forward the token), certificates use default
/// validation, and the token is never logged nor included in errors.
class HttpForjaApi implements ForjaApi {
  const HttpForjaApi({
    required this.origin,
    required this.token,
    this.timeout = const Duration(seconds: 15),
    this.idleTimeout = const Duration(seconds: 40),
  });

  final String origin;
  final String token;
  final Duration timeout;

  /// Forja sends a ping every 15 seconds: a longer silence means the
  /// connection is dead.
  final Duration idleTimeout;

  static const _maxResponseBytes = 8 * 1024 * 1024;

  /// Copying a repository, or waiting for an agent to stop, takes longer.
  static const _slow = Duration(minutes: 3);

  @override
  Future<String> scope() async {
    final scope = (await _object('GET', '/auth/me'))['scope'];
    if (scope is String) return scope;
    throw const ForjaFailure(ForjaFailureKind.badReply);
  }

  @override
  Future<int> lastEventId() async {
    final id = (await _object('GET', '/status'))['lastEventId'];
    if (id is int) return id;
    throw const ForjaFailure(ForjaFailureKind.badReply);
  }

  @override
  Future<List<ForjaProject>> projects() =>
      _list('/projects', ForjaProject.fromJson);

  @override
  Future<ForjaProject> createProject({
    required String name,
    required String description,
    required String kind,
    required ForjaSource source,
  }) async =>
      _parse(
          await _object('POST', '/projects',
              body: {
                'name': name,
                'description': description,
                'kind': kind,
                'source': source.toJson(),
              },
              timeout: _slow),
          ForjaProject.fromJson);

  @override
  Future<List<ForjaTemplate>> templates() =>
      _list('/templates', ForjaTemplate.fromJson);

  @override
  Future<List<ForjaRunner>> runners() =>
      _list('/runners', ForjaRunner.fromJson);

  @override
  Future<List<ForjaTask>> tasks({String? projectId, ForjaTaskStatus? status}) =>
      _list('/tasks', ForjaTask.fromJson, query: {
        if (projectId != null) 'projectId': projectId,
        if (status != null) 'status': status.name,
      });

  @override
  Future<ForjaTask> task(String id) async =>
      _parse(await _object('GET', '/tasks/$id'), ForjaTask.fromJson);

  @override
  Future<ForjaTask> createTask({
    required String projectId,
    required String goal,
    required String inspiration,
    required String runner,
    required String idempotencyKey,
  }) async =>
      _parse(
          await _object('POST', '/projects/$projectId/tasks', body: {
            'goal': goal,
            'inspiration': inspiration,
            'runner': runner,
          }, headers: {
            'Idempotency-Key': idempotencyKey
          }),
          ForjaTask.fromJson);

  @override
  Future<ForjaTask> cancelTask(String id) async => _parse(
      await _object('POST', '/tasks/$id/cancel', timeout: _slow),
      ForjaTask.fromJson);

  @override
  Future<ForjaDiff> diff(String taskId) async =>
      _parse(await _object('GET', '/tasks/$taskId/diff'), ForjaDiff.fromJson);

  @override
  Future<ForjaTask> revertTask(String id) async => _parse(
      await _object('POST', '/tasks/$id/revert', timeout: _slow),
      ForjaTask.fromJson);

  @override
  Future<ForjaSite> startSite(
          String projectId, ForjaTarget target) async =>
      _parse(
          await _object(
              'POST', '/projects/$projectId/sites/${target.name}/start',
              timeout: _slow),
          ForjaSite.fromJson);

  @override
  Future<ForjaSite> stopSite(String projectId, ForjaTarget target) async =>
      _parse(
          await _object(
              'POST', '/projects/$projectId/sites/${target.name}/stop',
              timeout: _slow),
          ForjaSite.fromJson);

  @override
  Future<Uri> siteView(String projectId, ForjaTarget target) async {
    final url = _parse(
        await _object('POST', '/projects/$projectId/sites/${target.name}/view'),
        (json) => Uri.parse(json['url'] as String));
    // The web view only opens the server that was configured, just as safely.
    final server = Uri.parse(origin);
    if (url.host != server.host || url.scheme != server.scheme) {
      throw const ForjaFailure(
          ForjaFailureKind.rejected,
          'Forja no está dando sus sitios en esta dirección. Entrá por la de '
          'tu red privada, la que termina en .ts.net.');
    }
    return url;
  }

  @override
  Future<String?> testNotice() async => _parse(
      await _object('POST', '/agentdeck/test', timeout: _slow),
      (json) => json['problem'] as String?);

  @override
  Future<List<ForjaEvent>> taskEvents(String taskId) async {
    final newestFirst = await _list('/events', ForjaEvent.fromJson,
        query: {'taskId': taskId, 'order': 'desc', 'limit': '1000'});
    return newestFirst.reversed.toList();
  }

  @override
  Stream<ForjaEvent> events({
    required int after,
    String? projectId,
    String? taskId,
    void Function()? onOpen,
  }) {
    final client = HttpClient()..connectionTimeout = timeout;
    late final StreamController<ForjaEvent> controller;
    StreamSubscription<String>? lines;

    Future<void> open() async {
      try {
        final request = await client
            .getUrl(_uri('/events/stream', {
              'after': '$after',
              if (projectId != null) 'projectId': projectId,
              if (taskId != null) 'taskId': taskId,
            }))
            .timeout(timeout);
        _authorize(request, accept: 'text/event-stream');
        // A compressing proxy would hold events back.
        request.headers.set(HttpHeaders.acceptEncodingHeader, 'identity');
        final response = await request.close().timeout(timeout);
        if (response.statusCode != HttpStatus.ok) {
          throw _failure(response.statusCode, await _read(response));
        }
        if (response.headers.contentType?.mimeType != 'text/event-stream') {
          throw const ForjaFailure(ForjaFailureKind.badReply);
        }
        if (controller.isClosed) return;
        onOpen?.call();
        var type = '';
        final data = StringBuffer();
        lines = response
            .timeout(idleTimeout)
            .transform(utf8.decoder)
            .transform(const LineSplitter())
            .listen((line) {
          if (line.isEmpty) {
            if (data.isNotEmpty && type != 'ping') {
              try {
                controller.add(
                    ForjaEvent.fromJson(jsonDecode(data.toString()) as Json));
              } catch (_) {
                // A message this version does not understand is skipped.
              }
            }
            type = '';
            data.clear();
          } else if (line.startsWith('event:')) {
            type = line.substring(6).trim();
          } else if (line.startsWith('data:')) {
            if (data.isNotEmpty) data.write('\n');
            data.write(line.substring(5).trimLeft());
          }
        }, onError: (Object _) {
          controller.addError(const ForjaFailure(ForjaFailureKind.unreachable));
          controller.close();
        }, onDone: controller.close, cancelOnError: true);
        if (controller.isPaused) lines?.pause();
      } catch (error) {
        if (controller.isClosed) return;
        controller.addError(error is ForjaFailure
            ? error
            : const ForjaFailure(ForjaFailureKind.unreachable));
        unawaited(controller.close());
      }
    }

    controller = StreamController<ForjaEvent>(
      onListen: open,
      onPause: () => lines?.pause(),
      onResume: () => lines?.resume(),
      onCancel: () {
        client.close(force: true);
        unawaited(lines?.cancel());
        if (!controller.isClosed) unawaited(controller.close());
      },
    );
    return controller.stream;
  }

  Uri _uri(String path, [Map<String, String> query = const {}]) =>
      Uri.parse('$origin/api/v1$path')
          .replace(queryParameters: query.isEmpty ? null : query);

  void _authorize(HttpClientRequest request, {required String accept}) {
    request.followRedirects = false;
    request.headers
      ..set(HttpHeaders.acceptHeader, accept)
      ..set(HttpHeaders.authorizationHeader, 'Bearer $token');
  }

  T _parse<T>(Json json, T Function(Json) parse) {
    try {
      return parse(json);
    } catch (_) {
      throw const ForjaFailure(ForjaFailureKind.badReply);
    }
  }

  Future<List<T>> _list<T>(String path, T Function(Json) parse,
      {Map<String, String> query = const {}}) async {
    final decoded = await _request('GET', path, query: query);
    try {
      return [for (final item in decoded as List) parse(item as Json)];
    } catch (_) {
      throw const ForjaFailure(ForjaFailureKind.badReply);
    }
  }

  Future<Json> _object(String method, String path,
      {Json? body,
      Map<String, String> headers = const {},
      Duration? timeout}) async {
    final decoded = await _request(method, path,
        body: body, headers: headers, timeout: timeout);
    if (decoded is Json) return decoded;
    throw const ForjaFailure(ForjaFailureKind.badReply);
  }

  Future<Object?> _request(String method, String path,
      {Map<String, String> query = const {},
      Json? body,
      Map<String, String> headers = const {},
      Duration? timeout}) async {
    final client = HttpClient()..connectionTimeout = this.timeout;
    try {
      final request =
          await client.openUrl(method, _uri(path, query)).timeout(this.timeout);
      _authorize(request, accept: 'application/json');
      headers.forEach(request.headers.set);
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(timeout ?? this.timeout);
      final decoded = await _read(response);
      if (response.statusCode ~/ 100 != 2) {
        throw _failure(response.statusCode, decoded);
      }
      return decoded;
    } on ForjaFailure {
      rethrow;
    } catch (_) {
      throw const ForjaFailure(ForjaFailureKind.unreachable);
    } finally {
      client.close(force: true);
    }
  }

  /// The body as JSON, or null when it is not JSON or is too big.
  Future<Object?> _read(HttpClientResponse response) async {
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in response.timeout(timeout)) {
      bytes.add(chunk);
      if (bytes.length > _maxResponseBytes) return null;
    }
    try {
      return jsonDecode(utf8.decode(bytes.takeBytes()));
    } on FormatException {
      return null;
    }
  }

  ForjaFailure _failure(int status, Object? body) {
    final message = body is Json ? body['message'] : null;
    final detail = switch (message) {
      String text => text,
      List<dynamic> list => list.join('\n'),
      _ => null,
    };
    return switch (status) {
      401 => const ForjaFailure(ForjaFailureKind.unauthorized),
      429 => const ForjaFailure(ForjaFailureKind.rateLimited),
      // The web proxy answers these when the API behind it is down.
      502 || 503 || 504 => const ForjaFailure(ForjaFailureKind.unreachable),
      // Without Forja's JSON, whatever answered is something else.
      _ when detail == null => const ForjaFailure(ForjaFailureKind.badReply),
      403 => ForjaFailure(ForjaFailureKind.forbidden, detail),
      404 => ForjaFailure(ForjaFailureKind.notFound, detail),
      _ => ForjaFailure(ForjaFailureKind.rejected, detail),
    };
  }
}
