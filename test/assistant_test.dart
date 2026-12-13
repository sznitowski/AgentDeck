import 'dart:async';
import 'dart:convert';

import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/assistant/assistant_page.dart';
import 'package:agentdeck/features/assistant/assistant_protocol.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/connections/infrastructure/platform_secure_credential_store.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _MemorySecrets implements SecretValueBackend {
  final values = <String, String>{};
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> delete(String key) async => values.remove(key);
}

class _TrustAll implements KnownHostRepository {
  KnownHost? host;
  @override
  Future<KnownHost?> find(String hostname, int port) async => host;
  @override
  Future<void> trust(KnownHost host) async => this.host = host;
  @override
  Future<void> revoke(String hostname, int port) async {}
  @override
  Future<void> replace(KnownHost host) async {}
  @override
  Future<void> delete(String hostname, int port) async {}
  @override
  Future<void> markSeen(String hostname, int port, DateTime at) async {}
}

/// Simulated server: every `agentdeck-ai chat` call goes to [answer].
class _AssistantHandle implements SshAssistantTransportHandle {
  _AssistantHandle(this.answer);
  Future<RemoteCommandResult> Function(String payload) answer;
  final payloads = <String>[];
  final _done = Completer<void>();

  @override
  Future<RemoteCommandResult> askAssistant(String payload) {
    payloads.add(payload);
    return answer(payload);
  }

  @override
  Future<void> get done => _done.future;
  @override
  Future<void> close() async {
    if (!_done.isCompleted) _done.complete();
  }
}

class _Transport implements SshTransport {
  _Transport(this.handle);
  final _AssistantHandle handle;
  @override
  Future<SshTransportHandle> open(
    ServerProfile profile,
    SshCredential credential,
    Future<bool> Function(String algorithm, String fingerprint) verifyHostKey,
    SshTimeouts timeouts,
  ) async {
    await verifyHostKey(
        'ssh-ed25519', 'SHA256:AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA');
    return handle;
  }
}

RemoteCommandResult _server(Map<String, Object> json, {int exitCode = 1}) =>
    RemoteCommandResult(exitCode, '${jsonEncode(json)}\n', '');

const _server1 = ServerProfile(
    id: 'srv',
    name: 'Lab',
    host: 'lab.example',
    username: 'dev',
    credentialId: 'cred');

void main() {
  group('buildAssistantRequest', () {
    test('a multibyte message over the code point limit is refused', () {
      final atLimit = '😀' * assistantMaxUserChars;
      expect(jsonDecode(buildAssistantRequest(const [], atLimit).payload), [
        {'role': 'user', 'content': atLimit}
      ]);
      expect(() => buildAssistantRequest(const [], '$atLimit😀'),
          throwsA(isA<AssistantLimitExceeded>()));
      // Graphemes are not the measure: one family emoji is 7 code points.
      final families = '👨‍👩‍👧‍👦' * 500; // 500 graphemes, 3500 code points
      expect(() => buildAssistantRequest(const [], families),
          throwsA(isA<AssistantLimitExceeded>()));
    });

    test('old exchanges are left out by bytes, the current message never', () {
      final history = <AssistantTurn>[
        for (var i = 0; i < 3; i++) ...[
          AssistantTurn.user('pregunta $i'),
          AssistantTurn.assistant('漢' * 8000), // 24 000 bytes each
        ],
      ];
      const current = 'última ñ 😀';
      final request = buildAssistantRequest(history, current);
      final sent = jsonDecode(request.payload) as List;
      expect(request.omittedExchanges, 2);
      expect(sent, hasLength(3));
      expect(sent.first['content'], 'pregunta 2'); // newest exchange kept
      expect(sent.last, {'role': 'user', 'content': current});
      expect(utf8.encode(request.payload).length + 1,
          lessThanOrEqualTo(assistantMaxRequestBytes));
    });

    test('at most three exchanges and only complete ones are sent', () {
      final history = <AssistantTurn>[
        for (var i = 0; i < 5; i++) ...[
          AssistantTurn.user('p$i'),
          AssistantTurn.assistant('r$i'),
        ],
      ];
      final request = buildAssistantRequest(history, 'ahora');
      final sent = jsonDecode(request.payload) as List;
      expect(sent.map((m) => m['content']),
          ['p2', 'r2', 'p3', 'r3', 'p4', 'r4', 'ahora']);
      expect(request.omittedExchanges, 2);
    });
  });

  group('interpretAssistantResult', () {
    test('a partial reply keeps its text and reason', () {
      final outcome = interpretAssistantResult(_server(
          {'reply': 'Parte', 'incomplete': 'max_output_tokens'},
          exitCode: 0));
      expect(outcome, isA<AssistantReply>());
      expect((outcome as AssistantReply).text, 'Parte');
      expect(outcome.partialReason, 'max_output_tokens');
    });

    test('every server error code has its own message', () {
      final messages = {
        for (final code in [
          'credential',
          'unauthorized',
          'forbidden',
          'model',
          'quota',
          'rate_limited',
          'timeout',
          'network',
          'too_large',
          'response_too_large',
          'request',
          'provider',
        ])
          code: (interpretAssistantResult(_server({'error': code}))
                  as AssistantFailure)
              .message,
      };
      expect(messages.values.toSet(), hasLength(messages.length));
    });
  });

  group('AssistantPage over a simulated SSH connection', () {
    late _AssistantHandle handle;
    late SshConnectionService connection;

    setUp(() async {
      handle =
          _AssistantHandle((_) async => _server({'reply': 'ok'}, exitCode: 0));
      final credentials = PlatformSecureCredentialStore(_MemorySecrets());
      await credentials.put('cred', utf8.encode('pw'));
      connection = SshConnectionService(
          credentials: credentials,
          knownHosts: _TrustAll(),
          transport: _Transport(handle));
      await connection.connect(_server1, approve: (_, __) async => true);
    });

    tearDown(() => connection.dispose());

    Future<void> open(WidgetTester tester) async {
      await tester
          .pumpWidget(MaterialApp(home: AssistantPage(connection: connection)));
    }

    Future<void> send(WidgetTester tester, String text) async {
      await tester.enterText(find.byType(TextField), text);
      await tester.tap(find.byTooltip('Enviar a OpenAI'));
      await tester.pump();
      await tester.pump();
    }

    String draft(WidgetTester tester) =>
        tester.widget<TextField>(find.byType(TextField)).controller!.text;

    String error(WidgetTester tester) =>
        tester.widget<Text>(find.byKey(const Key('assistant-error'))).data!;

    final failures = <String, (RemoteCommandResult, String)>{
      'rejected credentials': (
        _server({'error': 'unauthorized'}),
        'OpenAI rechazó la clave'
      ),
      'model unavailable': (
        _server({'error': 'model'}),
        'no está disponible para tu proyecto'
      ),
      'quota': (_server({'error': 'quota'}), 'saldo o cuota'),
      'rate limit': (
        _server({'error': 'rate_limited'}),
        'demasiadas solicitudes'
      ),
      'OpenAI timeout': (
        _server({'error': 'timeout'}),
        'No se reenvió automáticamente'
      ),
      'incomplete without text': (
        _server({'error': 'incomplete', 'reason': 'content_filter'}),
        'filtro de contenido'
      ),
    };
    failures.forEach((name, failure) {
      testWidgets('$name: clear message, draft kept, sent once',
          (tester) async {
        handle.answer = (_) async => failure.$1;
        await open(tester);
        await send(tester, '¿Por qué falla el build?');
        expect(error(tester), contains(failure.$2));
        expect(draft(tester), '¿Por qué falla el build?');
        expect(handle.payloads, hasLength(1));
        expect(find.text('OpenAI'), findsNothing); // no reply card
      });
    });

    testWidgets('SSH timeout and disconnection keep the draft, no retry',
        (tester) async {
      await open(tester);
      handle.answer =
          (_) async => throw const SshFailure(SshFailureKind.timeout);
      await send(tester, 'consulta');
      expect(error(tester), contains('tiempo de espera de SSH'));
      expect(draft(tester), 'consulta');

      handle.answer =
          (_) async => throw const SshFailure(SshFailureKind.closed);
      await tester.tap(find.byTooltip('Enviar a OpenAI'));
      await tester.pump();
      await tester.pump();
      expect(error(tester), contains('Se cortó la conexión SSH'));
      expect(draft(tester), 'consulta');
      expect(handle.payloads, hasLength(2)); // one per tap
    });

    testWidgets('a partial reply is shown in full and marked partial',
        (tester) async {
      final long = 'línea ' * 1500; // longer than the old 6000 cut
      handle.answer = (_) async => _server(
          {'reply': long, 'incomplete': 'max_output_tokens'},
          exitCode: 0);
      await open(tester);
      await send(tester, 'explicá');
      expect(find.text(long), findsOneWidget);
      expect(find.byKey(const Key('assistant-partial')), findsOneWidget);
      expect(find.textContaining('Respuesta parcial'), findsOneWidget);
      expect(draft(tester), isEmpty);
    });

    testWidgets('an oversized multibyte message is refused before sending',
        (tester) async {
      await open(tester);
      final message = '漢' * (assistantMaxUserChars + 1);
      await send(tester, message);
      expect(error(tester), contains('no se envió nada'));
      expect(handle.payloads, isEmpty);
      expect(draft(tester), message);
      expect(find.text('${assistantMaxUserChars + 1}/$assistantMaxUserChars'),
          findsOneWidget);
    });

    testWidgets('a long history is trimmed and the user is told',
        (tester) async {
      handle.answer = (_) async =>
          _server({'reply': '漢' * 16000}, exitCode: 0); // 48 000 bytes
      await open(tester);
      await send(tester, 'uno');
      await send(tester, 'dos');
      expect(find.byKey(const Key('assistant-notice')), findsOneWidget);
      final last = jsonDecode(handle.payloads.last) as List;
      expect(last.last, {'role': 'user', 'content': 'dos'});
      expect(last, hasLength(1));
      expect(utf8.encode(handle.payloads.last).length + 1,
          lessThanOrEqualTo(assistantMaxRequestBytes));
    });
  });
}
