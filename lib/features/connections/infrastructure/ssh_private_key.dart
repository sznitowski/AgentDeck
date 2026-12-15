import 'package:dartssh2/dartssh2.dart';

import '../domain/ssh_models.dart';

/// PEM types that dartssh2 can decode into key pairs.
const _supportedTypes = {
  'OPENSSH PRIVATE KEY',
  'RSA PRIVATE KEY',
  'EC PRIVATE KEY',
};

final _block = RegExp(
    r'-----BEGIN ([A-Z0-9 ]+)-----(.*?)-----END ([A-Z0-9 ]+)-----',
    dotAll: true);

final _publicKeyLine = RegExp(
    r'^(ssh-(rsa|ed25519|dss)|ecdsa-sha2-|sk-(ssh|ecdsa)-)\S*\s+AAAA',
    multiLine: true);

/// Rebuilds a pasted PEM block so whitespace introduced by copy and paste
/// (CRLF, indentation, trailing spaces, or line breaks turned into spaces)
/// does not corrupt the base64 body. The key material itself is unchanged.
String normalizePrivateKeyPem(String input) {
  final text = input.trim();
  final match = _block.firstMatch(text);
  if (match == null) return text;
  final type = match.group(1)!;
  final body = match.group(2)!;
  final String content;
  if (body.contains(':')) {
    // Legacy encrypted PEM keeps "Proc-Type:" / "DEK-Info:" header lines,
    // so only the per-line whitespace is cleaned.
    content = body
        .split(RegExp(r'\r?\n'))
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
  } else {
    content = body.replaceAll(RegExp(r'\s+'), '');
  }
  return '-----BEGIN $type-----\n$content\n-----END ${match.group(3)}-----\n';
}

/// Checks a pasted private key and passphrase without decrypting the key.
/// Returns null when the key can be stored; decryption is verified on connect.
PrivateKeyIssue? checkPrivateKeyInput(String key, String passphrase) {
  final structural = _structuralIssue(key);
  if (structural != null) return structural;
  final encrypted = _isEncrypted(normalizePrivateKeyPem(key));
  if (encrypted is PrivateKeyIssue) return encrypted;
  if (encrypted == true && passphrase.isEmpty) {
    return PrivateKeyIssue.passphraseRequired;
  }
  if (encrypted == false && passphrase.isNotEmpty) {
    return PrivateKeyIssue.passphraseNotNeeded;
  }
  return null;
}

/// Decodes a stored private key for authentication.
///
/// Throws [SshFailure] of kind [SshFailureKind.privateKey] with a
/// [PrivateKeyIssue] instead of the library's generic format errors. A
/// passphrase stored for an unencrypted key is ignored, because dartssh2
/// rejects that combination although the key itself is usable.
List<SSHKeyPair> decodePrivateKey(String key, String? passphrase) {
  final structural = _structuralIssue(key);
  if (structural != null) throw _failure(structural);
  final pem = normalizePrivateKeyPem(key);
  final encrypted = _isEncrypted(pem);
  if (encrypted is PrivateKeyIssue) throw _failure(encrypted);
  final secret = passphrase == null || passphrase.isEmpty ? null : passphrase;
  if (encrypted == true && secret == null) {
    throw _failure(PrivateKeyIssue.passphraseRequired);
  }
  try {
    final pairs = SSHKeyPair.fromPem(pem, encrypted == true ? secret : null);
    if (pairs.isEmpty) throw _failure(PrivateKeyIssue.incomplete);
    return pairs;
  } on SshFailure {
    rethrow;
  } on UnsupportedError {
    throw _failure(PrivateKeyIssue.unsupported);
  } catch (_) {
    // Wrong passphrases surface as decrypt/decode errors or as garbage that
    // fails to parse; an unencrypted key failing here is damaged.
    throw _failure(encrypted == true
        ? PrivateKeyIssue.passphraseIncorrect
        : PrivateKeyIssue.incomplete);
  }
}

SshFailure _failure(PrivateKeyIssue issue) =>
    SshFailure(SshFailureKind.privateKey, keyIssue: issue);

PrivateKeyIssue? _structuralIssue(String key) {
  final text = key.trim();
  if (text.contains('PuTTY-User-Key-File')) return PrivateKeyIssue.unsupported;
  if (_publicKeyLine.hasMatch(text) ||
      text.contains('PUBLIC KEY-----') ||
      text.startsWith('---- BEGIN SSH2 PUBLIC KEY')) {
    return PrivateKeyIssue.publicKey;
  }
  final begin =
      RegExp(r'-----BEGIN ([A-Z0-9 ]*PRIVATE KEY)-----').firstMatch(text);
  if (begin == null) return PrivateKeyIssue.notPrivateKey;
  final match = _block.firstMatch(text);
  if (match == null || match.group(1) != match.group(3)) {
    return PrivateKeyIssue.incomplete;
  }
  if (!_supportedTypes.contains(match.group(1))) {
    return PrivateKeyIssue.unsupported;
  }
  return null;
}

/// True/false for a readable container, or the issue that prevents reading it.
Object _isEncrypted(String pem) {
  try {
    return SSHKeyPair.isEncryptedPem(pem);
  } on UnsupportedError {
    return PrivateKeyIssue.unsupported;
  } catch (_) {
    return PrivateKeyIssue.incomplete;
  }
}
