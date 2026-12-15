import 'dart:io';
import 'dart:typed_data';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/connections/infrastructure/dart_ssh_transport.dart';
import 'package:agentdeck/features/connections/infrastructure/ssh_private_key.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter_test/flutter_test.dart';

// Throwaway keys built in memory for each run; nothing real is stored.
final _pair = OpenSSHEd25519KeyPair(
    Uint8List.fromList(List.generate(32, (i) => i)),
    Uint8List.fromList(List.generate(64, (i) => 255 - i)),
    'test');
final plainKey = _pair.toPem();
final encryptedKey = _pair.toPem(passphrase: 'test-passphrase', rounds: 2);
const publicKey =
    'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAABAgMEBQYHCAkKCwwNDg8QERITFBUWFxgZGhscHR4f test';

List<String> _lines(String pem) => pem.trim().split('\n');

Matcher _keyIssue(PrivateKeyIssue issue) => throwsA(isA<SshFailure>()
    .having((f) => f.kind, 'kind', SshFailureKind.privateKey)
    .having((f) => f.keyIssue, 'keyIssue', issue));

void main() {
  group('decodePrivateKey', () {
    test('accepts an OpenSSH key and an encrypted key with its passphrase', () {
      expect(decodePrivateKey(plainKey, null).single.type, 'ssh-ed25519');
      expect(decodePrivateKey(encryptedKey, 'test-passphrase'), hasLength(1));
    });

    test('ignores a passphrase stored for an unencrypted key', () {
      // dartssh2 throws ArgumentError here, which used to surface as protocol.
      expect(() => SSHKeyPair.fromPem(plainKey, 'x'), throwsArgumentError);
      expect(decodePrivateKey(plainKey, 'x'), hasLength(1));
    });

    test('repairs whitespace introduced by copy and paste', () {
      final lines = _lines(plainKey);
      for (final pasted in [
        lines.join(' '),
        lines.map((l) => '  $l \t').join('\r\n'),
      ]) {
        // Without normalisation these surfaced as a generic protocol error.
        expect(() => SSHKeyPair.fromPem(pasted), throwsFormatException);
        expect(decodePrivateKey(pasted, null), hasLength(1));
      }
      expect(decodePrivateKey('\n\n${lines.join('\n\n')}\n\n', null),
          hasLength(1));
    });

    test('reports a pasted public key', () {
      expect(() => decodePrivateKey(publicKey, null),
          _keyIssue(PrivateKeyIssue.publicKey));
      expect(
          () => decodePrivateKey(
              '-----BEGIN PUBLIC KEY-----\nAAAA\n-----END PUBLIC KEY-----',
              null),
          _keyIssue(PrivateKeyIssue.publicKey));
    });

    test('reports incomplete or damaged keys', () {
      final lines = _lines(plainKey);
      expect(() => decodePrivateKey(lines.take(3).join('\n'), null),
          _keyIssue(PrivateKeyIssue.incomplete));
      expect(
          () => decodePrivateKey(
              [lines.first, lines[1], lines.last].join('\n'), null),
          _keyIssue(PrivateKeyIssue.incomplete));
      expect(
          () => decodePrivateKey(
              plainKey.replaceFirst('END OPENSSH', 'END RSA'), null),
          _keyIssue(PrivateKeyIssue.incomplete));
    });

    test('reports text that is not a private key', () {
      expect(() => decodePrivateKey('a-password', null),
          _keyIssue(PrivateKeyIssue.notPrivateKey));
    });

    test('reports unsupported formats', () {
      expect(
          () => decodePrivateKey(
              '-----BEGIN PRIVATE KEY-----\nAAAA\n-----END PRIVATE KEY-----',
              null),
          _keyIssue(PrivateKeyIssue.unsupported));
      expect(
          () => decodePrivateKey(
              'PuTTY-User-Key-File-3: ssh-ed25519\nEncryption: none', null),
          _keyIssue(PrivateKeyIssue.unsupported));
    });

    test('reports a missing or wrong passphrase', () {
      expect(() => decodePrivateKey(encryptedKey, null),
          _keyIssue(PrivateKeyIssue.passphraseRequired));
      expect(() => decodePrivateKey(encryptedKey, ''),
          _keyIssue(PrivateKeyIssue.passphraseRequired));
      expect(() => decodePrivateKey(encryptedKey, 'wrong'),
          _keyIssue(PrivateKeyIssue.passphraseIncorrect));
    });
  });

  group('checkPrivateKeyInput', () {
    test('validates key and passphrase presence without decrypting', () {
      expect(checkPrivateKeyInput(plainKey, ''), isNull);
      expect(checkPrivateKeyInput(encryptedKey, 'anything'), isNull);
      expect(checkPrivateKeyInput(plainKey, 'x'),
          PrivateKeyIssue.passphraseNotNeeded);
      expect(checkPrivateKeyInput(encryptedKey, ''),
          PrivateKeyIssue.passphraseRequired);
      expect(checkPrivateKeyInput(publicKey, ''), PrivateKeyIssue.publicKey);
      expect(checkPrivateKeyInput('a-password', ''),
          PrivateKeyIssue.notPrivateKey);
    });
  });

  group('DartSshTransport', () {
    late ServerSocket server;
    late int accepted;
    const profile = ServerProfile(
        id: 'p',
        name: 'lab',
        host: '127.0.0.1',
        username: 'lab',
        credentialId: 'c',
        authenticationMethod: SshAuthenticationMethod.privateKey);
    const timeouts = SshTimeouts(
        tcp: Duration(seconds: 2),
        handshake: Duration(seconds: 2),
        authentication: Duration(seconds: 2));

    Future<SshFailure> open(SshCredential credential) async {
      try {
        await const DartSshTransport().open(
            ServerProfile(
                id: profile.id,
                name: profile.name,
                host: profile.host,
                port: server.port,
                username: profile.username,
                credentialId: profile.credentialId,
                authenticationMethod: credential.method),
            credential,
            (_, __) async => true,
            timeouts);
      } on SshFailure catch (failure) {
        return failure;
      }
      fail('connection should fail');
    }

    tearDown(() => server.close());

    test('rejects a bad key before opening the network connection', () async {
      accepted = 0;
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((socket) {
        accepted++;
        socket.destroy();
      });
      final failure = await open(const SshCredential.privateKey(publicKey));
      expect(failure.kind, SshFailureKind.privateKey);
      expect(failure.keyIssue, PrivateKeyIssue.publicKey);
      expect((await open(SshCredential.privateKey(encryptedKey))).keyIssue,
          PrivateKeyIssue.passphraseRequired);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(accepted, 0);
    });

    test('reports a peer that is not SSH-2 as a handshake failure', () async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((socket) {
        socket.write('SSH-1.5-legacy\r\n');
        socket.listen((_) {}, onError: (_) {}, onDone: socket.destroy);
      });
      final failure =
          await open(const SshCredential.password('not-a-real-password'));
      expect(failure.kind, SshFailureKind.handshake);
    });

    test('reports a silent peer as a timeout, not protocol', () async {
      server = await ServerSocket.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((socket) =>
          socket.listen((_) {}, onError: (_) {}, onDone: socket.destroy));
      final failure = await open(SshCredential.privateKey(plainKey));
      expect(failure.kind, SshFailureKind.timeout);
    });
  });
}
