import 'dart:convert';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/panel_sync/presentation/panel_sync_page.dart';
import 'package:agentdeck/features/servers/servers_page.dart';
import 'package:agentdeck/features/settings/settings_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/panel_fakes.dart';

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

class _NoTransport implements SshTransport {
  @override
  Future<SshTransportHandle> open(
          ServerProfile profile,
          SshCredential credential,
          Future<bool> Function(String algorithm, String fingerprint)
              verifyHostKey,
          SshTimeouts timeouts) =>
      throw const SshFailure(SshFailureKind.refused);
}

Future<void> _openPanel(WidgetTester tester, Harness h) async {
  await tester.pumpWidget(
      MaterialApp(home: Scaffold(body: SettingsPage(panelSync: h.service))));
  await tester.tap(find.byKey(const Key('settings-panel-sync')));
  await tester.pumpAndSettle();
}

Future<void> _pair(WidgetTester tester,
    {String code = 'abcd-efgh-ijkl-mnop'}) async {
  await tester.enterText(
      find.byKey(const Key('panel-url')), 'https://panel.example.com');
  await tester.enterText(find.byKey(const Key('panel-code')), code);
  await tester.tap(find.byKey(const Key('panel-pair')));
  await tester.pumpAndSettle();
}

Future<void> _tapVisible(WidgetTester tester, Finder finder) async {
  await _seek(tester, finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Future<void> _seek(WidgetTester tester, Finder finder) async {
  // Lazily built lists only contain what is on screen: look below, then above.
  for (final delta in [300.0, -300.0]) {
    if (finder.evaluate().isNotEmpty) break;
    try {
      await tester.scrollUntilVisible(finder, delta,
          scrollable: find.byType(Scrollable).last, maxScrolls: 20);
    } on StateError {
      // Not in that direction.
    }
  }
  await tester.ensureVisible(finder);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('pair, review and import one server with two projects',
      (tester) async {
    final h = Harness();
    h.client.validCode = 'abcd-efgh-ijkl-mnop';
    await _openPanel(tester, h);
    expect(find.text('Panel web'), findsWidgets);
    await _pair(tester);

    expect(find.text('VPS lab'), findsOneWidget);
    expect(
        find.textContaining('Vas a configurar su acceso SSH'), findsOneWidget);
    expect(find.text('API'), findsOneWidget);
    expect(
        find.textContaining('Agente preferido: Claude Code'), findsOneWidget);
    expect(find.textContaining('se confirma al detectarlo'), findsOneWidget);
    expect(h.servers.values, isEmpty, reason: 'nothing before confirming');

    await _tapVisible(tester, find.byKey(const Key('panel-apply')));
    expect(find.textContaining('3 nuevos'), findsOneWidget);
    expect(find.byKey(const Key('panel-missing-credentials')), findsOneWidget);
    expect(h.servers.values, hasLength(1));
    expect(h.projects.values, hasLength(2));

    // A second review finds nothing new.
    await _tapVisible(tester, find.byKey(const Key('panel-refresh')));
    await _seek(tester, find.byKey(const Key('panel-up-to-date')));
    expect(find.byKey(const Key('panel-up-to-date')), findsOneWidget);
    expect(find.byKey(const Key('panel-apply')), findsNothing);
  });

  testWidgets('a wrong or reused code explains what to do', (tester) async {
    final h = Harness();
    await _openPanel(tester, h);
    await _pair(tester, code: 'ZZZZ-ZZZZ-ZZZZ-ZZZZ');
    expect(find.textContaining('ya se usó o venció'), findsOneWidget);
    expect(h.connection.value, isNull);
  });

  testWidgets('the user can keep or decline the association', (tester) async {
    final h = Harness();
    h.client.validCode = 'abcd-efgh-ijkl-mnop';
    h.servers.values['mine'] = const ServerProfile(
        id: 'mine',
        name: 'Mi VPS',
        host: 'lab.example.com',
        username: 'dev',
        credentialId: 'keychain-ref');
    await _openPanel(tester, h);
    await _pair(tester);
    expect(find.textContaining('Coincide con «Mi VPS»'), findsOneWidget);
    final toggle = find.byKey(const Key('panel-associate-$srv'));
    expect(tester.widget<SwitchListTile>(toggle).value, isTrue);
    await _tapVisible(tester, toggle);
    expect(find.text('Se importa como registro separado.'), findsOneWidget);
    await _tapVisible(tester, find.byKey(const Key('panel-apply')));
    expect(h.servers.values, hasLength(2));
    expect(h.servers.values['mine']!.credentialId, 'keychain-ref');
  });

  testWidgets('a revoked device is told to pair again', (tester) async {
    final h = Harness();
    h.client.validCode = 'abcd-efgh-ijkl-mnop';
    await _openPanel(tester, h);
    await _pair(tester);
    await _tapVisible(tester, find.byKey(const Key('panel-apply')));
    h.client.revoked = true;
    await _tapVisible(tester, find.byKey(const Key('panel-refresh')));
    expect(find.textContaining('el panel lo revocó'), findsOneWidget);
    expect(find.byKey(const Key('panel-revoked')), findsOneWidget);
    expect(find.byKey(const Key('panel-code')), findsOneWidget);
  });

  testWidgets('an imported server without credential asks for SSH access',
      (tester) async {
    final h = Harness();
    h.client.json = snapshotJson(authMethod: 'password');
    await h.service.apply((await tester.runAsync(h.pairAndPreview))!);
    final imported = h.servers.values.values.single;
    final credentials = MemoryCredentials();
    final connection = SshConnectionService(
        credentials: credentials,
        knownHosts: _Hosts(),
        transport: _NoTransport());

    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: ServersPage(
                profiles: h.servers,
                credentials: credentials,
                knownHosts: _Hosts(),
                connection: connection))));
    await tester.pumpAndSettle();
    expect(find.textContaining('Falta configurar acceso SSH'), findsOneWidget);
    await tester.tap(find.text('VPS lab'));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('server-missing-credential')), findsOneWidget);
    final connect = find.widgetWithText(FilledButton, 'Connect');
    expect(tester.widget<FilledButton>(connect).onPressed, isNull);

    await _tapVisible(tester, find.byKey(const Key('server-configure-access')));
    // Saving without a credential is refused for a server that has none.
    await _tapVisible(tester, find.widgetWithText(FilledButton, 'Save'));
    expect(find.text('Enter name, host, user, valid port and a credential.'),
        findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('server-password')), 'lab-only-password');
    await _tapVisible(tester, find.widgetWithText(FilledButton, 'Save'));

    final saved = h.servers.values[imported.id]!;
    expect(saved.credentialId, isNotEmpty);
    expect(utf8.decode((await credentials.get(saved.credentialId))!),
        'lab-only-password');
    expect(find.byKey(const Key('server-missing-credential')), findsNothing);
    expect(tester.widget<FilledButton>(connect).onPressed, isNotNull);

    // The next panel import keeps the credential configured on the device.
    final plan = (await h.service.preview()).plan!;
    await h.service.apply(plan);
    expect(h.servers.values[imported.id]!.credentialId, saved.credentialId);
    await tester.pumpWidget(const SizedBox.shrink());
    await connection.dispose();
  });

  testWidgets('the panel page is reachable on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(390 * 3, 844 * 3);
    tester.view.devicePixelRatio = 3;
    addTearDown(tester.view.reset);
    final h = Harness();
    h.client.validCode = 'abcd-efgh-ijkl-mnop';
    await tester.pumpWidget(
        MaterialApp(home: PanelSyncPage(service: h.service, platform: 'ios')));
    await tester.pumpAndSettle();
    await _pair(tester);
    await _tapVisible(tester, find.byKey(const Key('panel-apply')));
    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('panel-result')), findsOneWidget);
  });
}
