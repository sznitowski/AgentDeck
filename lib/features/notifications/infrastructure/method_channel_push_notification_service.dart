import 'dart:async';

import 'package:flutter/services.dart';

import '../../../core/domain/events.dart';
import '../domain/push_notification_service.dart';

/// iOS implementation backed by the native `agentdeck/push` channel
/// (`ios/Runner/AppDelegate.swift`, `AgentDeckPushBridge`).
///
/// Native → Dart calls: `onToken` (new/rotated APNs token, lowercase hex),
/// `onForegroundNotification`, `onNotificationTap`, `onRegistrationError`.
/// Every platform failure degrades to "unknown"/null instead of throwing, so a
/// missing native side can never crash the app.
class MethodChannelPushNotificationService implements PushNotificationService {
  MethodChannelPushNotificationService({
    MethodChannel? channel,
    this.tokenTimeout = const Duration(seconds: 20),
  }) : _channel = channel ?? const MethodChannel('agentdeck/push') {
    _channel.setMethodCallHandler(_handleNativeCall);
  }

  final MethodChannel _channel;
  final Duration tokenTimeout;

  static final _hexToken = RegExp(r'^[0-9a-f]{64,200}$');

  final _tokenController = StreamController<String>.broadcast();
  final _foregroundController =
      StreamController<PushNotificationPayload>.broadcast();
  final _tapController = StreamController<NotificationDestination>.broadcast();
  NotificationDestination? _pendingTap;
  String? _lastRegistrationError;

  /// Last error reported by `didFailToRegisterForRemoteNotifications`, if any.
  String? get lastRegistrationError => _lastRegistrationError;

  /// Fetches a notification tap that launched the app (cold start).
  Future<void> initialize() async {
    try {
      final initial = await _channel
          .invokeMapMethod<String, dynamic>('getInitialNotification');
      if (initial != null) _pendingTap = destinationFrom(initial);
    } on PlatformException {
      // ignore: native side unavailable
    } on MissingPluginException {
      // ignore: not running on iOS
    }
  }

  @override
  Future<PushAuthorizationStatus> getAuthorizationStatus() =>
      _status('getAuthorizationStatus');

  @override
  Future<PushAuthorizationStatus> requestAuthorization() =>
      _status('requestAuthorization');

  Future<PushAuthorizationStatus> _status(String method) async {
    try {
      return parseStatus(await _channel.invokeMethod<String>(method));
    } on PlatformException {
      return PushAuthorizationStatus.unknown;
    } on MissingPluginException {
      return PushAuthorizationStatus.unknown;
    }
  }

  @override
  Future<String?> getDeviceToken() async {
    try {
      final token = await _channel
          .invokeMethod<String>('getDeviceToken')
          .timeout(tokenTimeout);
      return token != null && _hexToken.hasMatch(token) ? token : null;
    } on TimeoutException {
      return null;
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  @override
  Future<PushAppInfo> getAppInfo() async {
    Map<String, dynamic>? info;
    try {
      info = await _channel.invokeMapMethod<String, dynamic>('getAppInfo');
    } on PlatformException {
      info = null;
    } on MissingPluginException {
      info = null;
    }
    final env = info?['apnsEnvironment'];
    return PushAppInfo(
      bundleId: info?['bundleId'] as String? ?? 'com.forjaloop.agentdeck',
      appVersion: info?['appVersion'] as String? ?? '0.0.0',
      apnsEnvironment: env == 'sandbox' ? 'sandbox' : 'production',
    );
  }

  @override
  Stream<String> get onTokenRefresh => _tokenController.stream;

  @override
  Stream<PushNotificationPayload> get onForegroundNotification =>
      _foregroundController.stream;

  @override
  Stream<NotificationDestination> get onNotificationTap =>
      _tapController.stream;

  @override
  NotificationDestination? getPendingNotificationTap() => _pendingTap;

  @override
  void clearPendingNotificationTap() => _pendingTap = null;

  Future<dynamic> _handleNativeCall(MethodCall call) async {
    switch (call.method) {
      case 'onToken':
        final token = call.arguments;
        if (token is String && _hexToken.hasMatch(token)) {
          _tokenController.add(token);
        }
        return null;
      case 'onRegistrationError':
        _lastRegistrationError = call.arguments?.toString();
        return null;
      case 'onForegroundNotification':
        final payload = payloadFrom(_asMap(call.arguments));
        if (payload != null) _foregroundController.add(payload);
        return null;
      case 'onNotificationTap':
        final destination = destinationFrom(_asMap(call.arguments));
        if (destination != null) _tapController.add(destination);
        return null;
      default:
        throw MissingPluginException('Unknown method ${call.method}');
    }
  }

  static Map<String, dynamic> _asMap(Object? value) =>
      value is Map ? Map<String, dynamic>.from(value) : const {};

  static PushAuthorizationStatus parseStatus(String? value) {
    switch (value) {
      case 'notDetermined':
        return PushAuthorizationStatus.notDetermined;
      case 'authorized':
        return PushAuthorizationStatus.authorized;
      case 'denied':
        return PushAuthorizationStatus.denied;
      case 'provisional':
        return PushAuthorizationStatus.provisional;
      default:
        return PushAuthorizationStatus.unknown;
    }
  }

  /// Native sends `{title, body, agentdeck: {...relay metadata...}}`.
  static NotificationDestination? destinationFrom(Map<String, dynamic> map) {
    final meta = map['agentdeck'];
    if (meta is! Map) return null;
    final destination = meta['destination'];
    if (destination is Map) {
      return NotificationDestination.fromJson(
          Map<String, dynamic>.from(destination));
    }
    return NotificationDestination(
      route: 'notifications',
      projectId: meta['projectId'] as String?,
      serverId: meta['serverId'] as String?,
    );
  }

  static PushNotificationPayload? payloadFrom(Map<String, dynamic> map) {
    final meta = map['agentdeck'];
    if (meta is! Map) return null;
    final m = Map<String, dynamic>.from(meta);
    EventType? type;
    EventSeverity? severity;
    for (final t in EventType.values) {
      if (t.name == m['type']) type = t;
    }
    for (final s in EventSeverity.values) {
      if (s.name == m['severity']) severity = s;
    }
    return PushNotificationPayload(
      eventId: m['eventId'] as String? ?? '',
      type: type ?? EventType.agentWaitingUser,
      severity: severity ?? EventSeverity.info,
      title: map['title'] as String? ?? '',
      body: map['body'] as String? ?? '',
      serverId: m['serverId'] as String?,
      projectId: m['projectId'] as String?,
      destination: destinationFrom(map),
      isProduction: m['isProduction'] == true,
      receivedAt: DateTime.now().toUtc(),
    );
  }

  Future<void> dispose() async {
    _channel.setMethodCallHandler(null);
    await _tokenController.close();
    await _foregroundController.close();
    await _tapController.close();
  }
}
