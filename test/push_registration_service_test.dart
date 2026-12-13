import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:agentdeck/core/domain/installation_identity.dart';
import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/notifications/application/push_registration_service.dart';
import 'package:agentdeck/features/notifications/application/push_relay_pairing_service.dart';
import 'package:agentdeck/features/notifications/domain/push_device_registration.dart';
import 'package:agentdeck/features/notifications/domain/push_notification_service.dart';
import 'package:agentdeck/features/notifications/domain/push_relay_client.dart';
import 'package:agentdeck/features/notifications/domain/relay_config_repository.dart';
import 'package:agentdeck/features/notifications/infrastructure/push_notification_service_impl.dart';

const _relay = 'https://relay.example.com';
final _tokenA = 'aa' * 32;
final _tokenB = 'bb' * 32;

class _Identity implements InstallationIdentityRepository {
  @override
  Future<InstallationIdentity> getIdentity() async => InstallationIdentity(
      id: 'inst_${'1' * 32}', createdAt: DateTime.utc(2026));
}

class _Credentials implements SecureCredentialStore {
  final Map<String, List<int>> values = {};
  @override
  Future<void> put(String reference, List<int> secret) async =>
      values[reference] = secret;
  @override
  Future<List<int>?> get(String reference) async => values[reference];
  @override
  Future<void> delete(String reference) async => values.remove(reference);
}

class _RelayConfig implements RelayConfigRepository {
  String? url = _relay;
  @override
  Future<String?> getRelayUrl() async => url;
  @override
  Future<void> setRelayUrl(String? relayUrl) async => url = relayUrl;
  @override
  Future<void> readCheck() async {}
}

class _Registrations implements PushRegistrationRepository {
  PushDeviceRegistration? saved;
  @override
  Future<PushDeviceRegistration?> getRegistration() async => saved;
  @override
  Future<void> saveRegistration(PushDeviceRegistration registration) async =>
      saved = registration;
  @override
  Future<void> clear() async => saved = null;
}

class _Client implements PushRelayClient {
  final registered = <PushDeviceRegistration>[];
  final bearers = <String>[];
  RelayCallStatus next = RelayCallStatus.ok;
  Completer<void>? gate;

  @override
  Future<RelayCallResult> registerDevice(PushDeviceRegistration registration,
      {required String relayUrl, required String installationToken}) async {
    if (gate != null) await gate!.future;
    registered.add(registration);
    bearers.add(installationToken);
    return RelayCallResult(next);
  }

  @override
  Future<RelayCallResult> exchangePairingCode(
          {required String pairingCode,
          required String installationId,
          required String relayUrl}) async =>
      const RelayCallResult(RelayCallStatus.ok, installationToken: 'adt_x');
  @override
  Future<RelayCallResult> unregisterDevice(String deviceToken,
          {required String relayUrl,
          required String installationToken}) async =>
      const RelayCallResult(RelayCallStatus.ok);
  @override
  Future<Map<String, dynamic>> checkRelayHealth(
          {required String relayUrl}) async =>
      {'status': 'ok'};
}

void main() {
  late FakePushNotificationService push;
  late _Client client;
  late _Credentials credentials;
  late _RelayConfig relayConfig;
  late _Registrations registrations;
  late PushRegistrationService service;

  void pair() {
    credentials.values[PushRelayPairingService.credentialReference(_relay)!] =
        utf8.encode('adt_paired');
  }

  setUp(() {
    push = FakePushNotificationService(
        initialStatus: PushAuthorizationStatus.authorized,
        initialToken: _tokenA);
    push.appInfo = const PushAppInfo(
        bundleId: 'com.forjaloop.agentdeck',
        appVersion: '0.2.0',
        apnsEnvironment: 'production');
    client = _Client();
    credentials = _Credentials();
    relayConfig = _RelayConfig();
    registrations = _Registrations();
    service = PushRegistrationService(
      push: push,
      pairing: PushRelayPairingService(
          client: client, credentials: credentials, identity: _Identity()),
      identity: _Identity(),
      relayConfig: relayConfig,
      registrations: registrations,
      clock: () => DateTime.utc(2026, 12, 8),
    );
  });

  tearDown(() => service.dispose());

  test('nothing is sent without a relay, pairing, permission or token',
      () async {
    relayConfig.url = null;
    expect((await service.sync()).status, PushSyncStatus.relayNotConfigured);
    relayConfig.url = _relay;
    expect((await service.sync()).status, PushSyncStatus.notPaired);
    pair();
    push.setAuthorizationStatus(PushAuthorizationStatus.denied);
    expect((await service.sync()).status, PushSyncStatus.notAuthorized);
    push.setAuthorizationStatus(PushAuthorizationStatus.authorized);
    push.initialToken = null;
    expect((await service.sync()).status, PushSyncStatus.noToken);
    expect(client.registered, isEmpty);
  });

  test('registers token with the build identity over the paired relay',
      () async {
    pair();
    final result = await service.sync(privacyMode: 'projectOnly');
    expect(result.status, PushSyncStatus.registered);
    final reg = client.registered.single;
    expect(reg.deviceToken, _tokenA);
    expect(reg.installationId, 'inst_${'1' * 32}');
    expect(reg.bundleId, 'com.forjaloop.agentdeck');
    expect(reg.environment, 'production');
    expect(reg.appVersion, '0.2.0');
    expect(reg.privacyMode, 'projectOnly');
    expect(client.bearers.single, 'adt_paired');
    expect(registrations.saved?.deviceToken, _tokenA);
  });

  test('later syncs keep the last privacy mode unless told otherwise',
      () async {
    pair();
    await service.sync(privacyMode: 'generic');
    await service.sync();
    expect(client.registered.last.privacyMode, 'generic');
  });

  test('token rotation re-registers the new token automatically', () async {
    pair();
    service.start();
    await Future<void>.delayed(Duration.zero);
    await service.sync(); // wait for the launch registration
    push.emitTokenRefresh(_tokenB);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    await service.sync(token: _tokenB);
    expect(client.registered.map((r) => r.deviceToken), contains(_tokenB));
    expect(registrations.saved?.deviceToken, _tokenB);
  });

  test('a revoked installation reports unauthorized and clears pairing',
      () async {
    pair();
    client.next = RelayCallStatus.unauthorized;
    expect((await service.sync()).status, PushSyncStatus.unauthorized);
    expect(credentials.values, isEmpty);
    expect(registrations.saved, isNull);
  });

  test('other relay failures are reported and keep the pairing', () async {
    pair();
    client.next = RelayCallStatus.rateLimited;
    final result = await service.sync();
    expect(result.status, PushSyncStatus.failed);
    expect(result.relayStatus, RelayCallStatus.rateLimited);
    expect(credentials.values, isNotEmpty);
  });

  test('concurrent syncs run one after another', () async {
    pair();
    client.gate = Completer<void>();
    final first = service.sync(token: _tokenA);
    final second = service.sync(token: _tokenB);
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(client.registered, isEmpty);
    client.gate!.complete();
    await Future.wait([first, second]);
    expect(client.registered.map((r) => r.deviceToken), [_tokenA, _tokenB]);
  });
}
