import 'dart:async';

import '../../../core/domain/installation_identity.dart';
import '../domain/push_device_registration.dart';
import '../domain/push_notification_service.dart';
import '../domain/push_relay_client.dart';
import '../domain/relay_config_repository.dart';
import 'push_relay_pairing_service.dart';

enum PushSyncStatus {
  /// Token registered with the relay (bearer-authenticated).
  registered,
  relayNotConfigured,
  notPaired,
  notAuthorized,

  /// iOS did not hand out an APNs token (simulator, no network, no entitlement).
  noToken,

  /// The relay rejected the installation token (revoked); pairing was cleared.
  unauthorized,
  failed,
}

class PushSyncResult {
  const PushSyncResult(this.status, {this.relayStatus});
  final PushSyncStatus status;
  final RelayCallStatus? relayStatus;
}

/// Keeps the relay's copy of this device's APNs token current.
///
/// Called when the user enables notifications, after pairing, when the privacy
/// mode changes, on every app launch (Apple recommends registering at launch)
/// and whenever iOS rotates the token. It only ever uses the existing HTTPS
/// pairing (`PushRelayPairingService`), so the installation token stays in the
/// Keychain and is never sent to another relay.
class PushRegistrationService {
  PushRegistrationService({
    required this.push,
    required this.pairing,
    required this.identity,
    required this.relayConfig,
    required this.registrations,
    DateTime Function()? clock,
  }) : _clock = clock ?? (() => DateTime.now().toUtc());

  final PushNotificationService push;
  final PushRelayPairingService pairing;
  final InstallationIdentityRepository identity;
  final RelayConfigRepository relayConfig;
  final PushRegistrationRepository registrations;
  final DateTime Function() _clock;

  StreamSubscription<String>? _tokenSub;
  Future<PushSyncResult>? _inFlight;

  /// Registers at launch and re-registers on every token rotation.
  void start() {
    _tokenSub ??= push.onTokenRefresh.listen((token) {
      unawaited(sync(token: token));
    });
    unawaited(sync());
  }

  Future<void> dispose() async {
    await _tokenSub?.cancel();
    _tokenSub = null;
  }

  /// Serialized: concurrent callers (launch + token rotation) never race.
  Future<PushSyncResult> sync({String? privacyMode, String? token}) {
    final previous = _inFlight;
    final next = () async {
      if (previous != null) {
        try {
          await previous;
        } catch (_) {}
      }
      return _sync(privacyMode: privacyMode, token: token);
    }();
    _inFlight = next;
    return next;
  }

  Future<PushSyncResult> _sync({String? privacyMode, String? token}) async {
    final relayUrl = await relayConfig.getRelayUrl();
    if (relayUrl == null) {
      return const PushSyncResult(PushSyncStatus.relayNotConfigured);
    }
    if (!await pairing.isPaired(relayUrl)) {
      return const PushSyncResult(PushSyncStatus.notPaired);
    }
    final status = await push.getAuthorizationStatus();
    if (status != PushAuthorizationStatus.authorized &&
        status != PushAuthorizationStatus.provisional) {
      return const PushSyncResult(PushSyncStatus.notAuthorized);
    }
    final deviceToken = token ?? await push.getDeviceToken();
    if (deviceToken == null || deviceToken.isEmpty) {
      return const PushSyncResult(PushSyncStatus.noToken);
    }
    final info = await push.getAppInfo();
    final me = await identity.getIdentity();
    final previous = await registrations.getRegistration();
    final registration = PushDeviceRegistration(
      installationId: me.id,
      deviceToken: deviceToken,
      bundleId: info.bundleId,
      environment: info.apnsEnvironment,
      appVersion: info.appVersion,
      privacyMode: privacyMode ?? previous?.privacyMode ?? 'full',
      registeredAt: _clock(),
    );
    final result =
        await pairing.registerDevice(registration, relayUrl: relayUrl);
    if (result.isOk) {
      await registrations.saveRegistration(registration);
      return const PushSyncResult(PushSyncStatus.registered,
          relayStatus: RelayCallStatus.ok);
    }
    if (result.status == RelayCallStatus.unauthorized) {
      return const PushSyncResult(PushSyncStatus.unauthorized,
          relayStatus: RelayCallStatus.unauthorized);
    }
    return PushSyncResult(PushSyncStatus.failed, relayStatus: result.status);
  }
}
