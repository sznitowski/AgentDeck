import 'dart:convert';
import 'dart:io';

import '../../notifications/domain/relay_url_policy.dart';
import '../domain/panel_models.dart';
import '../domain/panel_sync_repositories.dart';

/// [PanelClient] over HTTPS (plain HTTP only for loopback labs).
///
/// Same transport rules as the Push Relay client: the origin policy is checked
/// before any byte is sent, redirects are never followed (they could forward
/// the bearer token), certificates use default validation, and no credential is
/// logged or returned in errors.
class HttpPanelClient implements PanelClient {
  const HttpPanelClient({this.timeout = const Duration(seconds: 15)});

  final Duration timeout;
  static const _maxResponseBytes = 2 * 1024 * 1024;

  @override
  Future<PanelPairResult> pair({
    required String origin,
    required String code,
    required String deviceName,
    required String platform,
  }) async {
    final uri = RelayUrlPolicy.endpoint(origin, '/api/v1/devices/pair');
    if (uri == null) return const PanelPairResult(PanelCallStatus.insecureUrl);
    final res = await _request('POST', uri, body: {
      'code': code,
      'deviceName': deviceName,
      'platform': platform,
    });
    final status = res.status;
    if (status == null)
      return const PanelPairResult(PanelCallStatus.unreachable);
    if (status == 200) {
      final token = res.json?['deviceToken'];
      final deviceId = res.json?['deviceId'];
      if (token is String && token.isNotEmpty && deviceId is String) {
        return PanelPairResult(PanelCallStatus.ok,
            deviceId: deviceId, deviceToken: token);
      }
      return const PanelPairResult(PanelCallStatus.invalidResponse);
    }
    if (status == 401)
      return const PanelPairResult(PanelCallStatus.invalidCode);
    return PanelPairResult(_failure(status));
  }

  @override
  Future<PanelSnapshotResult> snapshot({
    required String origin,
    required String deviceToken,
  }) async {
    final uri = RelayUrlPolicy.endpoint(origin, '/api/v1/sync/snapshot');
    if (uri == null) {
      return const PanelSnapshotResult(PanelCallStatus.insecureUrl);
    }
    final res = await _request('GET', uri, bearer: deviceToken);
    final status = res.status;
    if (status == null) {
      return const PanelSnapshotResult(PanelCallStatus.unreachable);
    }
    if (status != 200) return PanelSnapshotResult(_failure(status));
    try {
      return PanelSnapshotResult(PanelCallStatus.ok,
          snapshot: PanelSnapshot.fromJson(res.json));
    } on FormatException {
      return const PanelSnapshotResult(PanelCallStatus.invalidResponse);
    }
  }

  PanelCallStatus _failure(int status) => switch (status) {
        401 => PanelCallStatus.unauthorized,
        429 => PanelCallStatus.rateLimited,
        _ => PanelCallStatus.rejected,
      };

  Future<({int? status, Map<String, dynamic>? json})> _request(
      String method, Uri uri,
      {Map<String, dynamic>? body, String? bearer}) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.openUrl(method, uri).timeout(timeout);
      request.followRedirects = false;
      request.headers.set(HttpHeaders.acceptHeader, 'application/json');
      if (bearer != null) {
        request.headers.set(HttpHeaders.authorizationHeader, 'Bearer $bearer');
      }
      if (body != null) {
        final bytes = utf8.encode(jsonEncode(body));
        request.headers.contentType = ContentType.json;
        request.contentLength = bytes.length;
        request.add(bytes);
      }
      final response = await request.close().timeout(timeout);
      final bytes = <int>[];
      await for (final chunk in response.timeout(timeout)) {
        bytes.addAll(chunk);
        if (bytes.length > _maxResponseBytes) {
          return (status: response.statusCode, json: null);
        }
      }
      Map<String, dynamic>? json;
      try {
        final decoded = jsonDecode(utf8.decode(bytes));
        if (decoded is Map<String, dynamic>) json = decoded;
      } catch (_) {}
      return (status: response.statusCode, json: json);
    } catch (_) {
      return (status: null, json: null);
    } finally {
      client.close(force: true);
    }
  }
}
