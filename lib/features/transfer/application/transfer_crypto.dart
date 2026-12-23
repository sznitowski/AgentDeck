import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:pointycastle/export.dart';

import '../domain/transfer_models.dart';

/// Start of every transfer package. The rest is base64url without padding.
const transferPackagePrefix = 'AGENTDECK1.';

/// Package layout version (the byte after the prefix decodes).
const _layoutVersion = 1;
const _saltBytes = 16;
const _nonceBytes = 12;
const _tagBytes = 16;
const _headerBytes = 4;
const _maxPackageChars = 200000;

/// Crockford base32: no I, L, O or U, so a code read off a screen is hard to
/// mistype.
const _alphabet = '0123456789ABCDEFGHJKMNPQRSTVWXYZ';

/// scrypt cost. The default (N = 2^15, r = 8, p = 1) takes about 0.3 s on a
/// PC; with an 80-bit random code it makes guessing impractical.
class TransferKdf {
  const TransferKdf({this.log2N = 15, this.r = 8, this.p = 1});
  final int log2N;
  final int r;
  final int p;
}

/// A one-time code with 80 bits of randomness: 16 base32 characters shown
/// in four groups, such as `K7QM-2XPA-9TRD-WC4F`.
String newTransferCode([Random? random]) {
  final source = random ?? Random.secure();
  final chars =
      List.generate(16, (_) => _alphabet[source.nextInt(_alphabet.length)])
          .join();
  return [
    for (var i = 0; i < 16; i += 4) chars.substring(i, i + 4),
  ].join('-');
}

/// The 16 code characters without separators, or null when [input] is not a
/// code. Lower case, spaces and dashes are accepted, and the letters people
/// confuse with digits (O, I, L) are read as 0 and 1.
String? normalizeTransferCode(String input) {
  final cleaned = input
      .toUpperCase()
      .replaceAll(RegExp(r'[\s\-]'), '')
      .replaceAll('O', '0')
      .replaceAll(RegExp(r'[IL]'), '1');
  if (cleaned.length != 16) return null;
  for (final char in cleaned.split('')) {
    if (!_alphabet.contains(char)) return null;
  }
  return cleaned;
}

/// Encrypts [plaintext] with a key derived from [code]: scrypt, then
/// AES-256-GCM with the package header as associated data.
String sealTransfer(String plaintext, String code,
    {TransferKdf kdf = const TransferKdf(), Random? random}) {
  final normalized = normalizeTransferCode(code);
  if (normalized == null) throw ArgumentError.value(code, 'code');
  final source = random ?? Random.secure();
  final header = Uint8List.fromList([_layoutVersion, kdf.log2N, kdf.r, kdf.p]);
  final salt = _randomBytes(source, _saltBytes);
  final nonce = _randomBytes(source, _nonceBytes);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
        true,
        AEADParameters(KeyParameter(_deriveKey(normalized, salt, kdf)),
            _tagBytes * 8, nonce, _associatedData(header)));
  final sealed = cipher.process(Uint8List.fromList(utf8.encode(plaintext)));
  final bytes = BytesBuilder(copy: false)
    ..add(header)
    ..add(salt)
    ..add(nonce)
    ..add(sealed);
  return transferPackagePrefix +
      base64Url.encode(bytes.toBytes()).replaceAll('=', '');
}

/// Decrypts a package made by [sealTransfer]. Whitespace that messaging apps
/// insert (line breaks, spaces) is ignored.
String openTransfer(String package, String code) {
  final normalized = normalizeTransferCode(code);
  if (normalized == null) {
    throw const TransferFailure(TransferFailureKind.wrongCode);
  }
  final text = package.replaceAll(RegExp(r'\s'), '');
  if (!text.startsWith(transferPackagePrefix) ||
      text.length > _maxPackageChars) {
    throw const TransferFailure(TransferFailureKind.malformed);
  }
  final Uint8List bytes;
  try {
    final body = text.substring(transferPackagePrefix.length);
    bytes = base64Url.decode(body.padRight((body.length + 3) ~/ 4 * 4, '='));
  } on FormatException {
    throw const TransferFailure(TransferFailureKind.malformed);
  }
  if (bytes.length < _headerBytes + _saltBytes + _nonceBytes + _tagBytes) {
    throw const TransferFailure(TransferFailureKind.malformed);
  }
  final header = Uint8List.sublistView(bytes, 0, _headerBytes);
  if (header[0] != _layoutVersion) {
    throw const TransferFailure(TransferFailureKind.unsupported);
  }
  final kdf = TransferKdf(log2N: header[1], r: header[2], p: header[3]);
  // Bounds keep a crafted package from asking for gigabytes of memory.
  if (kdf.log2N < 10 ||
      kdf.log2N > 18 ||
      kdf.r < 1 ||
      kdf.r > 16 ||
      kdf.p < 1 ||
      kdf.p > 4) {
    throw const TransferFailure(TransferFailureKind.malformed);
  }
  final salt =
      Uint8List.sublistView(bytes, _headerBytes, _headerBytes + _saltBytes);
  final nonceStart = _headerBytes + _saltBytes;
  final nonce =
      Uint8List.sublistView(bytes, nonceStart, nonceStart + _nonceBytes);
  final sealed = Uint8List.sublistView(bytes, nonceStart + _nonceBytes);
  final cipher = GCMBlockCipher(AESEngine())
    ..init(
        false,
        AEADParameters(KeyParameter(_deriveKey(normalized, salt, kdf)),
            _tagBytes * 8, nonce, _associatedData(header)));
  final Uint8List plain;
  try {
    plain = cipher.process(sealed);
  } on InvalidCipherTextException {
    throw const TransferFailure(TransferFailureKind.wrongCode);
  } on ArgumentError {
    throw const TransferFailure(TransferFailureKind.malformed);
  }
  try {
    return utf8.decode(plain);
  } on FormatException {
    throw const TransferFailure(TransferFailureKind.malformed);
  }
}

Uint8List _deriveKey(String code, Uint8List salt, TransferKdf kdf) {
  final scrypt = Scrypt()
    ..init(ScryptParameters(1 << kdf.log2N, kdf.r, kdf.p, 32, salt));
  return scrypt.process(Uint8List.fromList(utf8.encode(code)));
}

Uint8List _associatedData(Uint8List header) =>
    Uint8List.fromList([...utf8.encode('agentdeck-transfer'), ...header]);

Uint8List _randomBytes(Random random, int length) =>
    Uint8List.fromList(List.generate(length, (_) => random.nextInt(256)));
