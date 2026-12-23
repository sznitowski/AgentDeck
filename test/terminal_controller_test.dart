import 'dart:async';
import 'dart:convert';

import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/core/domain/remote_contracts.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/copilot/application/copilot_conversation.dart';
import 'package:agentdeck/features/copilot/domain/copilot_models.dart';
import 'package:agentdeck/features/copilot/presentation/copilot_panel.dart';
import 'package:agentdeck/features/terminal/application/terminal_controller.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/services.dart';
import 'package:agentdeck/features/terminal/terminal_page.dart';

class MemorySecrets implements SecureCredentialStore {
  @override
  Future<List<int>?> get(String reference) async => utf8.encode('dummy');
  @override
  Future<void> put(String reference, List<int> value) async {}
  @override
  Future<void> delete(String reference) async {}
}

class MemoryHosts implements KnownHostRepository {
  @override
  Future<KnownHost?> find(String hostname, int port) async => null;
  @override
  Future<void> trust(KnownHost host) async {}
  @override
  Future<void> markSeen(String hostname, int port, DateTime at) async {}
  @override
  Future<void> revoke(String hostname, int port) async {}
  @override
  Future<void> replace(KnownHost host) async {}
  @override
  Future<void> delete(String hostname, int port) async {}
}

class FakeSession implements TerminalSession {
  final chunks = StreamController<List<int>>();
  final sent = <List<int>>[];
  final sizes = <String>[];
  int closes = 0;
  @override
  Stream<List<int>> get output => chunks.stream;
  @override
  Future<void> send(List<int> input) async => sent.add(input);
  @override
  Future<void> resize(int columns, int rows) async =>
      sizes.add('$columns:$rows');
  @override
  Future<void> close() async {
    closes++;
    await chunks.close();
  }
}

class FakeHandle implements SshTerminalTransportHandle {
  FakeHandle(this.session);
  final FakeSession session;
  final doneSignal = Completer<void>();
  int opens = 0;
  @override
  Future<void> get done => doneSignal.future;
  @override
  Future<TerminalSession> openTerminal(int columns, int rows) async {
    opens++;
    return session;
  }

  @override
  Future<void> close() async {
    if (!doneSignal.isCompleted) doneSignal.complete();
  }
}

class FakeTransport implements SshTransport {
  FakeTransport(this.handle);
  final FakeHandle handle;
  @override
  Future<SshTransportHandle> open(
      ServerProfile profile,
      SshCredential credential,
      Future<bool> Function(String, String) verifyHostKey,
      SshTimeouts timeouts) async {
    await verifyHostKey('ssh-ed25519', 'SHA256:${'A' * 43}');
    return handle;
  }
}

/// A text input delta in the form Flutter's Windows engine sends it. A
/// [start] and [end] of -1 mark an update that changes no text.
Map<String, Object?> windowsDelta(String oldText,
    {String text = '',
    int? start,
    int? end,
    int? caret,
    int composingBase = -1,
    int composingExtent = -1}) {
  final from = start ?? oldText.length;
  final selection = caret ?? from + text.length;
  return {
    'oldText': oldText,
    'deltaText': text,
    'deltaStart': from,
    'deltaEnd': end ?? from,
    'selectionBase': selection,
    'selectionExtent': selection,
    'selectionAffinity': 'TextAffinity.downstream',
    'selectionIsDirectional': false,
    'composingBase': composingBase,
    'composingExtent': composingExtent,
  };
}

/// Delivers [deltas] through the text input channel, as the engine does.
Future<void> sendDeltas(
    WidgetTester tester, List<Map<String, Object?>> deltas) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
      SystemChannels.textInput.name,
      SystemChannels.textInput.codec.encodeMethodCall(
          MethodCall('TextInputClient.updateEditingStateWithDeltas', <Object?>[
        -1,
        {'deltas': deltas}
      ])),
      (_) {});
  await tester.pump();
}

/// Presses [key] the way Flutter's Windows engine reports it: first the key
/// event with its [character], then, if the app leaves the event unhandled,
/// the key's [text] through the text input. [text] defaults to [character];
/// a dead key has none.
Future<void> windowsType(
    WidgetTester tester, LogicalKeyboardKey key, String character,
    {String? text}) async {
  final handled = await tester.sendKeyDownEvent(key, character: character);
  expect(handled, isFalse,
      reason: 'the terminal must leave "$character" to the text input');
  final typed = text ?? character;
  if (typed.isNotEmpty)
    await sendDeltas(tester, [windowsDelta('', text: typed)]);
  await tester.sendKeyUpEvent(key);
}

void main() {
  const profile = ServerProfile(
      id: 'one',
      name: 'Lab',
      host: '127.0.0.1',
      username: 'lab',
      credentialId: 'dummy',
      authenticationMethod: SshAuthenticationMethod.password);

  test('UTF-8 chunks, input, resize and channel cleanup', () async {
    final session = FakeSession();
    final handle = FakeHandle(session);
    final service = SshConnectionService(
        credentials: MemorySecrets(),
        knownHosts: MemoryHosts(),
        transport: FakeTransport(handle));
    await service.connect(profile, approve: (_, __) async => true);
    final terminal = TerminalController(service);
    final text = <String>[];
    final subscription = terminal.output.listen(text.add);
    await terminal.open();
    expect(handle.opens, 1);
    final bytes = utf8.encode('ñ🧪');
    session.chunks.add(bytes.sublist(0, 1));
    session.chunks.add(bytes.sublist(1, 3));
    session.chunks.add(bytes.sublist(3));
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(text.join(), 'ñ🧪');
    await terminal.send('é');
    expect(session.sent.single, utf8.encode('é'));
    terminal.resize(120, 40);
    terminal.resize(120, 40);
    await Future<void>.delayed(const Duration(milliseconds: 150));
    expect(session.sizes, ['120:40']);
    await terminal.close();
    expect(session.closes, 1);
    expect(service.state, ConnectionState.connected);
    await subscription.cancel();
    await service.dispose();
  });

  testWidgets('terminal page shows production, toolbar and connection loss',
      (tester) async {
    final session = FakeSession();
    final service = SshConnectionService(
        credentials: MemorySecrets(),
        knownHosts: MemoryHosts(),
        transport: FakeTransport(FakeHandle(session)));
    const production = ServerProfile(
        id: 'prod',
        name: 'Production lab',
        host: '127.0.0.1',
        username: 'lab',
        credentialId: 'dummy',
        environment: Environment.production,
        authenticationMethod: SshAuthenticationMethod.password);
    await service.connect(production, approve: (_, __) async => true);
    await tester.pumpWidget(MaterialApp(
        home: TerminalPage(profile: production, connection: service)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('PRODUCTION'), findsOneWidget);
    expect(find.text('Esc'), findsOneWidget);
    await tester.tap(find.byTooltip('Hide key toolbar'));
    await tester.pump();
    expect(find.text('Esc'), findsNothing);
    await tester.tap(find.byTooltip('Show key toolbar'));
    await tester.pump();
    await tester.tap(find.text('Esc'));
    await tester.pump();
    expect(session.sent.last, [27]);
    await session.chunks.close();
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.textContaining('CONNECTION LOST'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  });

  test('the key toolbar starts visible on phones and hidden on computers', () {
    expect(keyToolbarVisibleByDefault(TargetPlatform.iOS), isTrue);
    expect(keyToolbarVisibleByDefault(TargetPlatform.android), isTrue);
    for (final platform in [
      TargetPlatform.windows,
      TargetPlatform.linux,
      TargetPlatform.macOS
    ]) {
      expect(keyToolbarVisibleByDefault(platform), isFalse);
    }
  });

  test('only Windows and Linux replace the terminal shortcuts', () {
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS
    ]) {
      expect(terminalShortcutsFor(platform), isNull);
    }
    for (final platform in [TargetPlatform.windows, TargetPlatform.linux]) {
      final activators = terminalShortcutsFor(platform)!
          .keys
          .cast<SingleActivator>()
          .where((a) => a.trigger == LogicalKeyboardKey.keyA);
      expect(activators.map((a) => (a.control, a.shift)), [(true, true)]);
    }
  });

  testWidgets('on a computer the key toolbar starts hidden', (tester) async {
    final session = FakeSession();
    final service = SshConnectionService(
        credentials: MemorySecrets(),
        knownHosts: MemoryHosts(),
        transport: FakeTransport(FakeHandle(session)));
    await service.connect(profile, approve: (_, __) async => true);
    await tester.pumpWidget(
        MaterialApp(home: TerminalPage(profile: profile, connection: service)));
    await tester.pump(const Duration(milliseconds: 100));
    expect(find.text('Esc'), findsNothing);
    await tester.tap(find.byTooltip('Show key toolbar'));
    await tester.pump();
    expect(find.text('Esc'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  }, variant: TargetPlatformVariant.desktop());

  testWidgets(
      'on Windows Ctrl+A reaches the shell and Ctrl+Shift selects, copies '
      'and pastes', (tester) async {
    final clipboard = <String>[];
    tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (!call.method.startsWith('Clipboard.')) return null;
      clipboard.add(call.method);
      return call.method == 'Clipboard.getData'
          ? <String, Object?>{'text': 'ls'}
          : null;
    });
    addTearDown(() => tester.binding.defaultBinaryMessenger
        .setMockMethodCallHandler(SystemChannels.platform, null));
    final session = FakeSession();
    final service = SshConnectionService(
        credentials: MemorySecrets(),
        knownHosts: MemoryHosts(),
        transport: FakeTransport(FakeHandle(session)));
    await service.connect(profile, approve: (_, __) async => true);
    await tester.pumpWidget(
        MaterialApp(home: TerminalPage(profile: profile, connection: service)));
    await tester.pump(const Duration(milliseconds: 100));

    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    expect(session.sent.last, [1]);

    final sentBefore = session.sent.length;
    await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyA);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyC);
    await tester.pump();
    expect(session.sent, hasLength(sentBefore));
    expect(clipboard, ['Clipboard.setData']);

    await tester.sendKeyEvent(LogicalKeyboardKey.keyV);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
    await tester.pump();
    await tester.pump();
    expect(clipboard, ['Clipboard.setData', 'Clipboard.getData']);
    expect(utf8.decode(session.sent.last), 'ls');
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('a shell opened for a project moves to its folder',
      (tester) async {
    final session = FakeSession();
    final service = SshConnectionService(
        credentials: MemorySecrets(),
        knownHosts: MemoryHosts(),
        transport: FakeTransport(FakeHandle(session)));
    await service.connect(profile, approve: (_, __) async => true);
    await tester.pumpWidget(MaterialApp(
        home: TerminalPage(
            profile: profile,
            connection: service,
            initialDirectory: '/home/lab/repos/forja-back')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(
        session.sent.map(utf8.decode), ["cd '/home/lab/repos/forja-back'\r"]);
    await tester.pumpWidget(const SizedBox.shrink());
    await service.dispose();
  });

  group('copilot button', () {
    const copilot = CopilotTarget(
        serverId: 'lab',
        sessionName: 'ad_agent_claude_0123456789abcdef_8db8e436',
        workingDirectory: '/home/lab/repos/forja-back',
        agentName: 'Claude Code',
        providerId: 'claude');

    Future<SshConnectionService> openWithCopilot(
        WidgetTester tester, Size size) async {
      CopilotConversation.resetAll();
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = SshConnectionService(
          credentials: MemorySecrets(),
          knownHosts: MemoryHosts(),
          transport: FakeTransport(FakeHandle(FakeSession())));
      await service.connect(profile, approve: (_, __) async => true);
      await tester.pumpWidget(MaterialApp(
          home: TerminalPage(
              profile: profile, connection: service, copilot: copilot)));
      await tester.pump(const Duration(milliseconds: 100));
      return service;
    }

    testWidgets('opens beside the terminal on a wide window', (tester) async {
      final service = await openWithCopilot(tester, const Size(1400, 900));
      expect(find.byType(CopilotPanel), findsNothing);
      await tester.tap(find.byKey(const Key('terminal-copilot')));
      await tester.pump();
      expect(find.byType(CopilotPanel), findsOneWidget);
      expect(find.byType(CopilotPage), findsNothing);
      await tester.tap(find.byKey(const Key('copilot-close')));
      await tester.pump();
      expect(find.byType(CopilotPanel), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
    });

    testWidgets('opens on its own page on a narrow window', (tester) async {
      final service = await openWithCopilot(tester, const Size(500, 900));
      await tester.tap(find.byKey(const Key('terminal-copilot')));
      await tester.pumpAndSettle();
      expect(find.byType(CopilotPage), findsOneWidget);
      expect(find.text('Copiloto · forja-back'), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
    });

    testWidgets('only an agent terminal shows it', (tester) async {
      final session = FakeSession();
      final service = SshConnectionService(
          credentials: MemorySecrets(),
          knownHosts: MemoryHosts(),
          transport: FakeTransport(FakeHandle(session)));
      await service.connect(profile, approve: (_, __) async => true);
      await tester.pumpWidget(MaterialApp(
          home: TerminalPage(profile: profile, connection: service)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.byKey(const Key('terminal-copilot')), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
    });
  });

  test('only Windows replaces xterm\'s text input', () {
    expect(terminalReplacesXtermTextInput(TargetPlatform.windows), isTrue);
    for (final platform in [
      TargetPlatform.iOS,
      TargetPlatform.android,
      TargetPlatform.macOS,
      TargetPlatform.linux
    ]) {
      expect(terminalReplacesXtermTextInput(platform), isFalse);
    }
  });

  group('on Windows', () {
    late FakeSession session;
    late SshConnectionService service;
    late int sentBefore;
    String typed() => session.sent.skip(sentBefore).map(utf8.decode).join();

    Future<void> openTerminal(WidgetTester tester) async {
      session = FakeSession();
      service = SshConnectionService(
          credentials: MemorySecrets(),
          knownHosts: MemoryHosts(),
          transport: FakeTransport(FakeHandle(session)));
      await service.connect(profile, approve: (_, __) async => true);
      await tester.pumpWidget(MaterialApp(
          home: TerminalPage(profile: profile, connection: service)));
      await tester.pump(const Duration(milliseconds: 100));
      sentBefore = session.sent.length;
    }

    Future<void> closeTerminal(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
    }

    final windows = TargetPlatformVariant.only(TargetPlatform.windows);

    testWidgets('the terminal types through a text input that names the view',
        (tester) async {
      await openTerminal(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      expect(tester.testTextInput.setClientArgs!['viewId'], tester.view.viewId);
      expect(tester.testTextInput.setClientArgs!['enableDeltaModel'], isTrue);

      await windowsType(tester, LogicalKeyboardKey.keyL, 'l');
      await windowsType(tester, LogicalKeyboardKey.keyS, 's');
      await tester.sendKeyEvent(LogicalKeyboardKey.enter);
      // AltGr arrives as Ctrl+Alt. On the Latin American layout AltGr and the
      // + key type ~, and Flutter reports that key as =; AltGr+Q types @.
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await tester.sendKeyDownEvent(LogicalKeyboardKey.altRight);
      await windowsType(tester, LogicalKeyboardKey.equal, '~');
      await windowsType(tester, LogicalKeyboardKey.keyQ, '@');
      await tester.sendKeyUpEvent(LogicalKeyboardKey.altRight);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      await tester.pump();

      expect(typed(), 'ls\r~@');
      await closeTerminal(tester);
    }, variant: windows);

    testWidgets('a dead accent waits for the next key and Alt codes arrive',
        (tester) async {
      await openTerminal(tester);
      // The dead ´ key: Flutter reports the accent as the key's character,
      // but Windows types nothing until the next key.
      await windowsType(tester, LogicalKeyboardKey.semicolon, '´', text: '');
      await windowsType(tester, LogicalKeyboardKey.keyO, 'ó');
      // Alt+126: Windows sends ~ when Alt is released, with no key event.
      await sendDeltas(tester, [windowsDelta('', text: '~')]);

      expect(typed(), 'ó~');
      await closeTerminal(tester);
    }, variant: windows);

    testWidgets('IME text reaches the shell once composition ends',
        (tester) async {
      await openTerminal(tester);
      await sendDeltas(tester, [
        windowsDelta('',
            start: -1, end: -1, caret: 0, composingBase: 0, composingExtent: 0),
        windowsDelta('', text: 'に', composingBase: 0, composingExtent: 1),
        windowsDelta('に',
            text: 'にほ', start: 0, end: 1, composingBase: 0, composingExtent: 2),
      ]);
      expect(typed(), '');

      await sendDeltas(
          tester, [windowsDelta('にほ', start: -1, end: -1, caret: 2)]);
      expect(typed(), 'にほ');
      await closeTerminal(tester);
    }, variant: windows);

    testWidgets('text sent before the reset applies is typed once',
        (tester) async {
      await openTerminal(tester);
      await sendDeltas(tester, [windowsDelta('', text: 'a')]);
      final reset = tester.testTextInput.log
          .lastWhere((call) => call.method == 'TextInput.setEditingState');
      expect((reset.arguments as Map)['text'], '');
      // The engine made this delta before it applied that reset.
      await sendDeltas(tester, [windowsDelta('a', text: 'b')]);
      await sendDeltas(tester, [windowsDelta('', text: 'c')]);

      expect(typed(), 'abc');
      await closeTerminal(tester);
    }, variant: windows);

    testWidgets('the text input closes without focus or connection',
        (tester) async {
      await openTerminal(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      FocusManager.instance.primaryFocus!.unfocus();
      await tester.pump();
      expect(tester.testTextInput.hasAnyClients, isFalse);

      await closeTerminal(tester);
      await openTerminal(tester);
      expect(tester.testTextInput.hasAnyClients, isTrue);
      await session.chunks.close();
      await tester.pump(const Duration(milliseconds: 100));
      expect(find.textContaining('CONNECTION LOST'), findsOneWidget);
      expect(tester.testTextInput.hasAnyClients, isFalse);
      await closeTerminal(tester);
    }, variant: windows);
  });

  test('remote channel loss prevents further writes and closes safely',
      () async {
    final session = FakeSession();
    final service = SshConnectionService(
        credentials: MemorySecrets(),
        knownHosts: MemoryHosts(),
        transport: FakeTransport(FakeHandle(session)));
    await service.connect(profile, approve: (_, __) async => true);
    final terminal = TerminalController(service);
    await terminal.open();
    await session.chunks.close();
    await Future<void>.delayed(const Duration(milliseconds: 20));
    expect(terminal.status, TerminalStatus.lost);
    await terminal.send('ignored');
    expect(session.sent, isEmpty);
    await terminal.close();
    await service.dispose();
  });
}
