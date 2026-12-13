import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:agentdeck/features/notifications/domain/push_notification_service.dart';
import 'package:agentdeck/features/notifications/infrastructure/method_channel_push_notification_service.dart';

const _channel = MethodChannel('agentdeck/push');
final _hex = 'ab' * 32;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<String> calls;
  late Map<String, Object? Function()> answers;
  late MethodChannelPushNotificationService service;

  setUp(() {
    calls = [];
    answers = {};
    messenger.setMockMethodCallHandler(_channel, (call) async {
      calls.add(call.method);
      final answer = answers[call.method];
      if (answer == null) throw MissingPluginException();
      return answer();
    });
    service = MethodChannelPushNotificationService(
        channel: _channel, tokenTimeout: const Duration(milliseconds: 200));
  });

  tearDown(() async {
    messenger.setMockMethodCallHandler(_channel, null);
    await service.dispose();
  });

  /// Simulates a call made by the native side (AppDelegate.swift).
  Future<void> nativeCalls(String method, [Object? args]) async {
    await messenger.handlePlatformMessage(
      _channel.name,
      const StandardMethodCodec().encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  test('authorization status strings map to the enum', () async {
    for (final entry in {
      'notDetermined': PushAuthorizationStatus.notDetermined,
      'authorized': PushAuthorizationStatus.authorized,
      'denied': PushAuthorizationStatus.denied,
      'provisional': PushAuthorizationStatus.provisional,
      'whatever': PushAuthorizationStatus.unknown,
    }.entries) {
      answers['getAuthorizationStatus'] = () => entry.key;
      expect(await service.getAuthorizationStatus(), entry.value);
    }
    answers['requestAuthorization'] = () => 'authorized';
    expect(await service.requestAuthorization(),
        PushAuthorizationStatus.authorized);
  });

  test('a missing native side degrades instead of throwing', () async {
    expect(await service.getAuthorizationStatus(),
        PushAuthorizationStatus.unknown);
    expect(await service.getDeviceToken(), isNull);
    final info = await service.getAppInfo();
    expect(info.apnsEnvironment, 'production');
    await service.initialize();
    expect(service.getPendingNotificationTap(), isNull);
  });

  test('platform errors degrade too', () async {
    answers['getDeviceToken'] =
        () => throw PlatformException(code: 'apns', message: 'no entitlement');
    expect(await service.getDeviceToken(), isNull);
  });

  test('device tokens must be lowercase hex', () async {
    answers['getDeviceToken'] = () => _hex;
    expect(await service.getDeviceToken(), _hex);
    answers['getDeviceToken'] = () => 'not-a-token';
    expect(await service.getDeviceToken(), isNull);
    answers['getDeviceToken'] = () => 'AB' * 32;
    expect(await service.getDeviceToken(), isNull);
  });

  test('a token that never arrives times out to null', () async {
    messenger.setMockMethodCallHandler(_channel, (call) async {
      await Future<void>.delayed(const Duration(seconds: 5));
      return _hex;
    });
    expect(await service.getDeviceToken(), isNull);
  });

  test('app info carries bundle, version and the APNs environment', () async {
    answers['getAppInfo'] = () => {
          'bundleId': 'com.forjaloop.agentdeck',
          'appVersion': '0.2.0',
          'apnsEnvironment': 'sandbox',
        };
    final info = await service.getAppInfo();
    expect(info.bundleId, 'com.forjaloop.agentdeck');
    expect(info.appVersion, '0.2.0');
    expect(info.apnsEnvironment, 'sandbox');
    answers['getAppInfo'] = () => {'apnsEnvironment': 'weird'};
    expect((await service.getAppInfo()).apnsEnvironment, 'production');
  });

  test('native token rotations reach the stream; junk is dropped', () async {
    final tokens = <String>[];
    final sub = service.onTokenRefresh.listen(tokens.add);
    await nativeCalls('onToken', _hex);
    await nativeCalls('onToken', 'garbage');
    await nativeCalls('onToken', null);
    await Future<void>.delayed(Duration.zero);
    expect(tokens, [_hex]);
    await sub.cancel();
  });

  test('registration errors are kept for diagnostics', () async {
    await nativeCalls('onRegistrationError', 'no valid aps-environment');
    expect(service.lastRegistrationError, contains('aps-environment'));
  });

  test('taps and foreground notifications carry the relay destination',
      () async {
    final taps = [];
    final foreground = <PushNotificationPayload>[];
    final s1 = service.onNotificationTap.listen(taps.add);
    final s2 = service.onForegroundNotification.listen(foreground.add);
    final payload = {
      'title': 'Codex needs input',
      'body': 'Approve command?',
      'agentdeck': {
        'eventId': 'evt_1',
        'type': 'agentWaitingUser',
        'severity': 'actionRequired',
        'projectId': 'proj_1',
        'destination': {
          'route': 'agent_terminal',
          'projectId': 'proj_1',
          'tmuxSessionName': 'ad_agent_x'
        },
      },
    };
    await nativeCalls('onNotificationTap', payload);
    await nativeCalls('onForegroundNotification', payload);
    await nativeCalls('onNotificationTap', {'title': 'no metadata'});
    await Future<void>.delayed(Duration.zero);
    expect(taps.single.route, 'agent_terminal');
    expect(taps.single.tmuxSessionName, 'ad_agent_x');
    expect(foreground.single.eventId, 'evt_1');
    expect(foreground.single.title, 'Codex needs input');
    await s1.cancel();
    await s2.cancel();
  });

  test('a tap that launched the app is available after initialize', () async {
    answers['getInitialNotification'] = () => {
          'agentdeck': {
            'destination': {'route': 'agent_terminal', 'projectId': 'p'}
          }
        };
    await service.initialize();
    expect(service.getPendingNotificationTap()?.route, 'agent_terminal');
    service.clearPendingNotificationTap();
    expect(service.getPendingNotificationTap(), isNull);
  });
}
