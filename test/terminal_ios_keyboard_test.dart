import 'dart:convert';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/copilot/application/copilot_conversation.dart';
import 'package:agentdeck/features/copilot/domain/copilot_models.dart';
import 'package:agentdeck/features/terminal/terminal_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ios_keyboard.dart';
import 'terminal_controller_test.dart'
    show FakeHandle, FakeSession, FakeTransport, MemoryHosts, MemorySecrets;

const _profile = ServerProfile(
    id: 'one',
    name: 'Lab',
    host: '127.0.0.1',
    username: 'lab',
    credentialId: 'dummy',
    authenticationMethod: SshAuthenticationMethod.password);
const _agent = CopilotTarget(
    serverId: 'lab',
    sessionName: 'ad_agent_claude_0123456789abcdef_8db8e436',
    workingDirectory: '/home/lab/repos/forja-back',
    agentName: 'Claude Code',
    providerId: 'claude');

void main() {
  late FakeSession session;
  late IosKeyboard keyboard;
  final iPhone = TargetPlatformVariant.only(TargetPlatform.iOS);

  String bytes() => session.sent.map(utf8.decode).join();
  LineReader reader() => LineReader()..feed(bytes());

  Future<void> remote(WidgetTester tester, String output) async {
    session.chunks.add(utf8.encode(output));
    await tester.pump(const Duration(milliseconds: 20));
    await tester.pump();
  }

  /// Opens the terminal, runs [body] and closes it.
  void onIPhone(String description, Future<void> Function(WidgetTester) body,
      {bool agent = false, Size size = const Size(390, 508)}) {
    testWidgets(description, (tester) async {
      tester.view.physicalSize = size;
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      CopilotConversation.resetAll();
      session = FakeSession();
      keyboard = IosKeyboard(tester);
      final service = SshConnectionService(
          credentials: MemorySecrets(),
          knownHosts: MemoryHosts(),
          transport: FakeTransport(FakeHandle(session)));
      await service.connect(_profile, approve: (_, __) async => true);
      await tester.pumpWidget(MaterialApp(
          home: TerminalPage(
              profile: _profile,
              connection: service,
              copilot: agent ? _agent : null)));
      await tester.pump(const Duration(milliseconds: 100));
      session.sent.clear();
      await body(tester);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await service.dispose();
    }, variant: iPhone);
  }

  Future<void> press(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key('terminal-key-$key')));
    await tester.pump();
  }

  for (final agent in [false, true]) {
    group(agent ? 'an agent terminal' : 'a plain terminal', () {
      onIPhone('deletes what was typed and Return is Enter', agent: agent,
          (tester) async {
        expect(keyboard.visible, isTrue);
        await keyboard.type('ls -lq');
        await keyboard.delete();
        await keyboard.type('a');
        await keyboard.enter();
        expect(bytes(), 'ls -lq\x7fa\r');
        expect(reader().entered, ['ls -la']);
        await keyboard.type('ñandú');
        await keyboard.enter();
        expect(reader().entered, ['ls -la', 'ñandú']);
      });

      onIPhone('deletes text it did not type, for as long as it is held',
          agent: agent, (tester) async {
        for (var i = 0; i < 450; i++) {
          await keyboard.delete();
        }
        expect(bytes(), '\x7f' * 450);
        expect(keyboard.resets, lessThan(10));
      });

      onIPhone('a held Delete that takes words deletes those words',
          agent: agent, (tester) async {
        await keyboard.insert('git commit --amend');
        await keyboard.deleteWord();
        expect(reader().line, 'git commit ');
        await keyboard.deleteWord();
        await keyboard.deleteWord();
        expect(reader().line, '');
        session.sent.clear();
        // Nothing typed is left: it goes on in short steps.
        await keyboard.deleteWord();
        expect(bytes(), '\x7f' * 5);
        await keyboard.deleteWord();
        expect(bytes(), '\x7f' * 10);
      });

      onIPhone(
          'text pasted from the keyboard is typed, and several lines '
          'do not run',
          agent: agent, (tester) async {
        await remote(tester, '\x1b[?2004h');
        await keyboard.insert('echo hola');
        expect(bytes(), 'echo hola');
        await keyboard.insert('uno\ndos\n');
        expect(bytes(), 'echo hola\x1b[200~uno\rdos\r\x1b[201~');
        session.sent.clear();
        await keyboard.enter();
        expect(bytes(), '\r');
      });

      onIPhone('typing faster than the app answers loses and repeats nothing',
          agent: agent, (tester) async {
        keyboard.slow = true;
        await keyboard.type('echo a b');
        await keyboard.enter();
        await keyboard.type('pwx');
        await keyboard.delete();
        await keyboard.type('d');
        keyboard.catchUp();
        await keyboard.enter();
        expect(reader().entered, ['echo a b', 'pwd']);
      });

      onIPhone('emoji and accents are deleted whole', agent: agent,
          (tester) async {
        await keyboard.type('a👩‍💻é');
        await keyboard.delete();
        await keyboard.delete();
        expect(bytes(), 'a👩‍💻é\x7f\x7f');
      });

      onIPhone('composed text arrives once finished', agent: agent,
          (tester) async {
        await keyboard.type('a');
        await keyboard.mark('に');
        await keyboard.mark('にほ');
        expect(bytes(), 'a');
        await keyboard.insertMarked('日本');
        expect(bytes(), 'a日本');
      });
    });
  }

  group('the corrector', () {
    onIPhone('is on for an agent, and its changes reach the prompt',
        agent: true, (tester) async {
      expect(keyboard.config!['autocorrect'], isTrue);
      expect(keyboard.config!['enableSuggestions'], isTrue);
      await keyboard.type('arregla el botom');
      await keyboard.correct('botom', 'botón');
      await keyboard.type(' ');
      expect(reader().line, 'arregla el botón ');
      await keyboard.correct('arregla', 'arreglá');
      expect(reader().line, 'arreglá el botón ');
    });

    onIPhone('changes the last word before Return sends it', agent: true,
        (tester) async {
      await keyboard.type('hola mudno');
      await keyboard.correct('mudno', 'mundo');
      await keyboard.enter();
      expect(reader().entered, ['hola mundo']);
    });

    onIPhone('predictions and dictation, which rewrites itself', agent: true,
        (tester) async {
      await keyboard.type('quie');
      await keyboard.correct('quie', 'quiero ');
      await keyboard.insert('probar');
      await keyboard.correct('probar', 'probar la aplicación');
      await keyboard.insert(' ahora');
      expect(reader().line, 'quiero probar la aplicación ahora');
    });

    onIPhone('forgets what was typed once another key moves the cursor',
        agent: true, (tester) async {
      await keyboard.type('hola');
      await press(tester, 'Izquierda');
      expect(keyboard.text.trim(), isEmpty);
      await keyboard.delete();
      expect(bytes(), 'hola\x1b[D\x7f');
    });

    onIPhone('is off in a plain terminal and can be turned on', (tester) async {
      expect(keyboard.config!['autocorrect'], isFalse);
      await tester.tap(find.byKey(const Key('terminal-more-keys')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Autocorrector'));
      await tester.pumpAndSettle();
      expect(keyboard.config!['autocorrect'], isTrue);
      expect(keyboard.visible, isTrue);
      await keyboard.type('hoal');
      await keyboard.correct('hoal', 'hola');
      await keyboard.enter();
      expect(reader().entered, ['hola']);
    });

    onIPhone('stays out of a password', agent: true, (tester) async {
      await remote(tester, '[sudo] password for lab: ');
      expect(keyboard.config!['autocorrect'], isFalse);
      expect(keyboard.config!['enableSuggestions'], isFalse);
      // sudo shows nothing, and the keys work the same.
      await keyboard.type('Clave 12x');
      await keyboard.delete();
      await keyboard.type('3');
      await keyboard.enter();
      expect(reader().entered, ['Clave 123']);
      await remote(tester, '\r\nlab@vps:~\$ ');
      expect(keyboard.config!['autocorrect'], isTrue);
    });
  });

  test('recognises who asks for a password', () {
    for (final line in [
      '[sudo] password for lab: ',
      '[sudo] contraseña para lab: ',
      "Enter passphrase for key '/home/lab/.ssh/id': ",
      'Password:',
    ]) {
      expect(asksForPassword(line), isTrue, reason: line);
    }
    expect(asksForPassword('lab@vps:~\$ echo password'), isFalse);
    expect(asksForPassword(''), isFalse);
  });

  test('pasted text cannot end its own paste', () {
    expect(terminalPasteText('a\r\nb\x1b[201~\nrm'), 'a\rb[201~\rrm');
  });

  group('the key bar', () {
    onIPhone('sends each key', (tester) async {
      const keys = {
        'Esc': '\x1b',
        'Tab': '\t',
        'Ctrl+C': '\x03',
        'Borrar': '\x7f',
        'Enter': '\r',
        'Izquierda': '\x1b[D',
        'Arriba': '\x1b[A',
        'Abajo': '\x1b[B',
        'Derecha': '\x1b[C',
      };
      for (final MapEntry(key: name, value: sent) in keys.entries) {
        session.sent.clear();
        await press(tester, name);
        expect(bytes(), sent, reason: name);
      }
      expect(keyboard.visible, isTrue, reason: 'the keyboard stays open');
    });

    onIPhone('Delete repeats while held', (tester) async {
      final gesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('terminal-key-Borrar'))));
      await tester.pump(const Duration(milliseconds: 600));
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 70));
      }
      await gesture.up();
      final held = bytes().length;
      expect(held, greaterThan(8));
      await tester.pump(const Duration(seconds: 1));
      expect(bytes(), '\x7f' * held);
    });

    onIPhone('pastes the clipboard without running it', (tester) async {
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform,
          (call) async =>
              call.method == 'Clipboard.getData' ? {'text': 'uno\ndos'} : null);
      addTearDown(() => tester.binding.defaultBinaryMessenger
          .setMockMethodCallHandler(SystemChannels.platform, null));
      await remote(tester, '\x1b[?2004h');
      await press(tester, 'Pegar');
      await tester.pump();
      expect(bytes(), '\x1b[200~uno\rdos\x1b[201~');
    });

    onIPhone('Ctrl applies to the next letter', (tester) async {
      await tester.tap(find.byKey(const Key('terminal-more-keys')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Ctrl con la próxima tecla'));
      await tester.pumpAndSettle();
      await keyboard.type('rs');
      expect(bytes(), '\x12s');
    });

    onIPhone('Enter and Delete are in sight, and large, on a small phone',
        size: const Size(320, 300), (tester) async {
      for (final key in ['Enter', 'Borrar']) {
        final target = find.byKey(Key('terminal-key-$key'));
        expect(target.hitTestable(), findsOneWidget);
        final size = tester.getSize(target);
        expect(size.height, greaterThanOrEqualTo(44));
        expect(size.width, greaterThanOrEqualTo(60));
      }
    });
  });

  onIPhone('a tap brings back a dismissed keyboard', (tester) async {
    keyboard.visible = false;
    // A scroll does not.
    await tester.dragFrom(const Offset(100, 200), const Offset(0, 60));
    await tester.pump(const Duration(milliseconds: 400));
    expect(keyboard.visible, isFalse);
    await tester.tapAt(const Offset(100, 200));
    await tester.pump(const Duration(milliseconds: 400));
    expect(keyboard.visible, isTrue);
  });

  onIPhone('a physical keyboard types, deletes and enters', (tester) async {
    // iOS types the character only if the app leaves the key unhandled.
    final handled =
        await tester.sendKeyDownEvent(LogicalKeyboardKey.keyL, character: 'l');
    expect(handled, isFalse);
    await keyboard.insert('l');
    await tester.sendKeyUpEvent(LogicalKeyboardKey.keyL);
    await tester.sendKeyEvent(LogicalKeyboardKey.backspace);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(bytes(), 'l\x7f\r');
  });
}
