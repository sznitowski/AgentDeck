/// Remembers Forja's address. It is not a secret; the token lives in the
/// Keychain, never here.
abstract interface class ForjaAddressRepository {
  /// Normalized origin, or null when none is configured.
  Future<String?> get();
  Future<void> set(String? origin);
  Future<void> readCheck();
}
