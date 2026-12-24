import 'dart:math';
import 'dart:convert';

import '../../../core/domain/remote_contracts.dart';
import '../../notifications/domain/relay_url_policy.dart';
import '../domain/forja_address_repository.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';

typedef ForjaApiFactory = ForjaApi Function(String origin, String token);

/// Where Forja is and how to enter: the address in app storage, the token in
/// the Keychain under a reference made from that address, so a token is only
/// ever sent to the server it was entered for.
class ForjaService {
  ForjaService({
    required this.addresses,
    required this.credentials,
    required ForjaApiFactory connect,
  }) : _connect = connect;

  final ForjaAddressRepository addresses;
  final SecureCredentialStore credentials;
  final ForjaApiFactory _connect;

  static String credentialReference(String origin) => 'forja-token:$origin';

  /// The origin in [raw], or null if it cannot be used. People type addresses
  /// without the scheme on a phone (HTTPS is assumed), or paste the API's.
  static String? normalizeAddress(String raw) {
    final text = raw.trim().replaceFirst(RegExp(r'/api/v1/?$'), '');
    if (text.isEmpty) return null;
    return RelayUrlPolicy.normalize(
        text.contains('://') ? text : 'https://$text');
  }

  Future<String?> address() => addresses.get();

  Future<bool> hasToken() async {
    final origin = await addresses.get();
    return origin != null && await _token(origin) != null;
  }

  /// The API of the configured server.
  Future<ForjaApi> api() async {
    final origin = await addresses.get();
    final token = origin == null ? null : await _token(origin);
    if (origin == null || token == null) {
      throw const ForjaFailure(ForjaFailureKind.notConfigured);
    }
    return _connect(origin, token);
  }

  /// Checks and saves. [origin] comes from [normalizeAddress]; an empty
  /// [token] keeps the one saved for that address.
  ///
  /// Returns what the token allows, or null when Forja could not be reached:
  /// it is saved anyway, to be used once the network is back. Throws and saves
  /// nothing when the server refuses the token or is not Forja.
  Future<String?> save(String origin, String token) async {
    final typed = token.trim();
    final secret = typed.isEmpty ? await _token(origin) : typed;
    if (secret == null) {
      throw const ForjaFailure(ForjaFailureKind.notConfigured);
    }
    String? scope;
    try {
      scope = await _connect(origin, secret).scope();
    } on ForjaFailure catch (failure) {
      if (failure.kind != ForjaFailureKind.unreachable) rethrow;
    }
    final previous = await addresses.get();
    if (typed.isNotEmpty) {
      await credentials.put(credentialReference(origin), utf8.encode(typed));
    }
    await addresses.set(origin);
    if (previous != null && previous != origin) {
      await credentials.delete(credentialReference(previous));
    }
    return scope;
  }

  /// Removes the token and the address from this device.
  Future<void> forget() async {
    final origin = await addresses.get();
    if (origin != null) await credentials.delete(credentialReference(origin));
    await addresses.set(null);
  }

  Future<String?> _token(String origin) async {
    final bytes = await credentials.get(credentialReference(origin));
    return bytes == null || bytes.isEmpty ? null : utf8.decode(bytes);
  }
}

/// Identifies one request: repeating it after a network failure must not
/// create the task twice.
String newForjaRequestKey() {
  final random = Random.secure();
  return List.generate(
      16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0')).join();
}

/// The [chosen] agent if it can work, or the real one if there is one: the
/// test agent does not do what it is asked.
ForjaRunner? pickForjaRunner(List<ForjaRunner> runners, [String? chosen]) {
  ForjaRunner? find(bool Function(ForjaRunner) test) =>
      runners.where((runner) => runner.available && test(runner)).firstOrNull;
  return find((runner) => runner.id == chosen) ??
      find((runner) => runner.id != ForjaRunner.testId) ??
      find((runner) => true);
}
