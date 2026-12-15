import 'dart:convert';
import 'dart:typed_data';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/connections/infrastructure/platform_secure_credential_store.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:agentdeck/features/servers/servers_page.dart';
import 'package:dartssh2/dartssh2.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

// Throwaway keys generated per run; none of these values are real.
final _pair = OpenSSHEd25519KeyPair(Uint8List(32), Uint8List(64), 'test');
final plainKey = _pair.toPem();
final encryptedKey = _pair.toPem(passphrase: 'test-passphrase', rounds: 2);
const publicKey =
    'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA test';

class _Secrets implements SecretValueBackend {
  final values = <String, String>{};
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _Profiles implements ServerProfileRepository {
  final values = <String, ServerProfile>{};
  @override
  Future<List<ServerProfile>> all() async => values.values.toList();
  @override
  Future<ServerProfile?> find(String id) async => values[id];
  @override
  Future<void> save(ServerProfile profile) async =>
      values[profile.id] = profile;
  @override
  Future<void> delete(String id) async => values.remove(id);
}

class _Hosts implements KnownHostRepository {
  @override
  Future<KnownHost?> find(String hostname, int port) async => null;
  @override
  Future<void> trust(KnownHost host) async {}
  @override
  Future<void> revoke(String hostname, int port) async {}
  @override
  Future<void> replace(KnownHost host) async {}
  @override
  Future<void> delete(String hostname, int port) async {}
  @override
  Future<void> markSeen(String hostname, int port, DateTime at) async {}
}

class _FailingTransport implements SshTransport {
  _FailingTransport(this.failure);
  final SshFailure failure;
  SshCredential? credential;
  @override
  Future<SshTransportHandle> open(
      ServerProfile profile,
      SshCredential credential,
      Future<bool> Function(String algorithm, String fingerprint) verifyHostKey,
      SshTimeouts timeouts) async {
    this.credential = credential;
    throw failure;
  }
}

class _Harness {
  final secrets = _Secrets();
  final profiles = _Profiles();
  late final credentials = PlatformSecureCredentialStore(secrets);
  late final _FailingTransport transport;
  late final SshConnectionService connection;

  _Harness(
      [SshFailure failure = const SshFailure(SshFailureKind.authentication)]) {
    transport = _FailingTransport(failure);
    connection = SshConnectionService(
        credentials: credentials, knownHosts: _Hosts(), transport: transport);
  }

  ServerProfile get profile => profiles.values.values.single;
  String? secret(String? id) {
    final stored = secrets.values['agentdeck.credential.v1.$id'];
    return stored == null ? null : utf8.decode(base64Decode(stored));
  }

  List<String> get storedSecrets => [
        for (final value in secrets.values.values)
          utf8.decode(base64Decode(value))
      ];

  Future<void> pump(WidgetTester tester) async {
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServersPage(
                profiles: profiles,
                credentials: credentials,
                knownHosts: _Hosts(),
                connection: connection))));
    await tester.pumpAndSettle();
  }
}

Finder get _passwordField => find.byKey(const Key('server-password'));
Finder get _keyField => find.byKey(const Key('server-private-key'));
Finder get _passphraseField => find.byKey(const Key('server-passphrase'));

String _text(WidgetTester tester, Finder field) =>
    tester.widget<TextField>(field).controller!.text;

Future<void> _choose(WidgetTester tester, String method) async {
  final selector = find.byType(DropdownButton<SshAuthenticationMethod>);
  await tester.ensureVisible(selector);
  await tester.pumpAndSettle();
  await tester.tap(selector);
  await tester.pumpAndSettle();
  await tester.tap(find.text(method).last);
  await tester.pumpAndSettle();
}

Future<void> _openNew(WidgetTester tester) async {
  await tester.tap(find.byTooltip('Add server'));
  await tester.pumpAndSettle();
  await tester.enterText(find.widgetWithText(TextField, 'Name'), 'Lab');
  await tester.enterText(
      find.widgetWithText(TextField, 'Hostname'), 'lab.test');
  await tester.enterText(find.widgetWithText(TextField, 'Username'), 'dev');
}

Future<void> _save(WidgetTester tester) async {
  await tester.ensureVisible(find.widgetWithText(FilledButton, 'Save'));
  await tester.tap(find.widgetWithText(FilledButton, 'Save'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('password text does not carry into the private key field',
      (tester) async {
    final h = _Harness();
    await h.pump(tester);
    await _openNew(tester);
    await tester.enterText(_passwordField, 'typed-password');
    await _choose(tester, 'Private key');
    expect(_text(tester, _keyField), isEmpty);
    expect(_text(tester, _passphraseField), isEmpty);
    // Saving now must not turn the typed password into a "private key".
    await _save(tester);
    expect(find.text('Enter name, host, user, valid port and a credential.'),
        findsOneWidget);
    expect(h.profiles.values, isEmpty);
    await tester.enterText(_keyField, plainKey);
    await _save(tester);
    final profile = h.profile;
    expect(profile.authenticationMethod, SshAuthenticationMethod.privateKey);
    expect(h.secret(profile.credentialId), plainKey);
    expect(profile.passphraseCredentialId, isNull);
    expect(h.storedSecrets, isNot(contains('typed-password')));
  });

  testWidgets('private key and passphrase do not carry into Password',
      (tester) async {
    final h = _Harness();
    await h.pump(tester);
    await _openNew(tester);
    await _choose(tester, 'Private key');
    await tester.enterText(_keyField, encryptedKey);
    await tester.enterText(_passphraseField, 'test-passphrase');
    await _choose(tester, 'Password');
    expect(_text(tester, _passwordField), isEmpty);
    expect(_passphraseField, findsNothing);
    await tester.enterText(_passwordField, 'typed-password');
    // Switching back shows each method's own input again.
    await _choose(tester, 'Private key');
    expect(_text(tester, _keyField), encryptedKey);
    await _choose(tester, 'Password');
    expect(_text(tester, _passwordField), 'typed-password');
    await _save(tester);
    final profile = h.profile;
    expect(profile.authenticationMethod, SshAuthenticationMethod.password);
    expect(h.secret(profile.credentialId), 'typed-password');
    expect(profile.passphraseCredentialId, isNull);
    expect(h.storedSecrets, hasLength(1));
    // The service hands the transport a password credential only.
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    expect(h.transport.credential!.method, SshAuthenticationMethod.password);
    expect(h.transport.credential!.passphrase, isNull);
    expect(find.textContaining('rechazó la contraseña'), findsOneWidget);
  });

  testWidgets('editing without changing method keeps credentials',
      (tester) async {
    final h = _Harness();
    await h.pump(tester);
    await _openNew(tester);
    await _choose(tester, 'Private key');
    await tester.enterText(_keyField, encryptedKey);
    await tester.enterText(_passphraseField, 'test-passphrase');
    await _save(tester);
    final before = h.profile;
    expect(h.secret(before.passphraseCredentialId), 'test-passphrase');

    await tester.tap(find.widgetWithText(TextButton, 'Edit'));
    await tester.pumpAndSettle();
    expect(_text(tester, _keyField), isEmpty);
    await tester.enterText(
        find.widgetWithText(TextField, 'Name'), 'Lab edited');
    await _save(tester);
    final after = h.profile;
    expect(after.name, 'Lab edited');
    expect(after.credentialId, before.credentialId);
    expect(after.passphraseCredentialId, before.passphraseCredentialId);
    expect(h.secret(after.credentialId), encryptedKey);

    // Changing method still requires a new credential for the new method,
    // even if something was typed in the other method's field.
    await tester.tap(find.widgetWithText(TextButton, 'Edit'));
    await tester.pumpAndSettle();
    await tester.enterText(_keyField, plainKey);
    await _choose(tester, 'Password');
    await _save(tester);
    expect(find.text('Enter name, host, user, valid port and a credential.'),
        findsOneWidget);
    expect(h.profile.authenticationMethod, SshAuthenticationMethod.privateKey);
    await tester.enterText(_passwordField, 'typed-password');
    await _save(tester);
    final switched = h.profile;
    expect(switched.authenticationMethod, SshAuthenticationMethod.password);
    expect(h.secret(switched.credentialId), 'typed-password');
    expect(switched.passphraseCredentialId, isNull);
    expect(h.storedSecrets, hasLength(1));
  });

  testWidgets('save explains unusable private keys', (tester) async {
    final h = _Harness();
    await h.pump(tester);
    await _openNew(tester);
    await _choose(tester, 'Private key');
    for (final (key, passphrase, message) in [
      (publicKey, '', 'Pegaste la clave pública'),
      ('typed-password', '', 'no es una clave privada'),
      (plainKey.substring(0, 80), '', 'incompleta o dañada'),
      (encryptedKey, '', 'protegida con passphrase'),
      (plainKey, 'unneeded', 'no tiene passphrase'),
    ]) {
      await tester.enterText(_keyField, key);
      await tester.enterText(_passphraseField, passphrase);
      await _save(tester);
      expect(find.textContaining(message), findsOneWidget, reason: message);
      expect(h.profiles.values, isEmpty);
    }
  });

  testWidgets('connection failures name what to check', (tester) async {
    final h = _Harness(const SshFailure(SshFailureKind.privateKey,
        keyIssue: PrivateKeyIssue.passphraseIncorrect));
    final profile = const ServerProfile(
        id: 'one',
        name: 'Lab',
        host: 'lab.test',
        username: 'dev',
        credentialId: 'key-ref',
        authenticationMethod: SshAuthenticationMethod.privateKey);
    await h.profiles.save(profile);
    await h.credentials.put('key-ref', utf8.encode(plainKey));
    await h.pump(tester);
    await tester.tap(find.text('Lab'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Connect'));
    await tester.pumpAndSettle();
    expect(find.textContaining('La passphrase no abre esta clave'),
        findsOneWidget);
    expect(find.textContaining('protocol'), findsNothing);
  });
}
