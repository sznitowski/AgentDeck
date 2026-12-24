import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/copilot/application/copilot_conversation.dart';
import 'package:agentdeck/features/copilot/application/copilot_service.dart';
import 'package:agentdeck/features/copilot/domain/copilot_models.dart';
import 'package:agentdeck/features/copilot/presentation/copilot_panel.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ios_keyboard.dart';

class FakeCopilotService implements CopilotService {
  final asked = <String>[];
  final sent = <String>[];
  CopilotFailure? failure;

  @override
  SshConnectionService get connection => throw UnimplementedError();

  @override
  Future<CopilotContext> readAgent(CopilotTarget target) async =>
      const CopilotContext(screen: '');

  @override
  Future<CopilotMessage> ask(CopilotTarget target, List<CopilotMessage> history,
      String request) async {
    asked.add(request);
    final error = failure;
    if (error != null) throw error;
    return const CopilotMessage(CopilotRole.copilot, 'El agente terminó.',
        prompt: 'Corré npm test');
  }

  @override
  Future<void> sendToAgent(CopilotTarget target, String prompt) async =>
      sent.add(prompt);
}

const target = CopilotTarget(
  serverId: 'srv',
  sessionName: 'ad_agent_claude_0123456789abcdef_8db8e436',
  workingDirectory: '/home/dev/repos/forja-back',
  agentName: 'Claude Code',
  providerId: 'claude',
);

Future<FakeCopilotService> showPanel(WidgetTester tester) async {
  CopilotConversation.resetAll();
  final service = FakeCopilotService();
  await tester.pumpWidget(MaterialApp(
      home: Scaffold(body: CopilotPanel(target: target, service: service))));
  return service;
}

void main() {
  testWidgets('a suggestion asks, and the proposed prompt is sent on tap',
      (tester) async {
    final service = await showPanel(tester);
    expect(find.textContaining('lee la conversación y la pantalla'),
        findsOneWidget);

    await tester.tap(find.text('Próximo paso'));
    await tester.pumpAndSettle();
    expect(service.asked, ['Proponé el próximo paso y armame el prompt.']);
    expect(find.text('El agente terminó.'), findsOneWidget);
    expect(find.text('Corré npm test'), findsOneWidget);
    expect(service.sent, isEmpty, reason: 'nothing is sent without a tap');

    await tester.tap(find.byKey(const Key('copilot-send-prompt-1')));
    await tester.pumpAndSettle();
    expect(service.sent, ['Corré npm test']);
    expect(find.text('Enviado a Claude Code'), findsOneWidget);
    expect(find.text('Enviado · reenviar'), findsOneWidget);
  });

  testWidgets('an edited prompt is sent as edited', (tester) async {
    final service = await showPanel(tester);
    await tester.enterText(find.byKey(const Key('copilot-input')), 'resumí');
    await tester.tap(find.byKey(const Key('copilot-send')));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const Key('copilot-edit-prompt-1')));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('copilot-edit-field')), 'Corré npm run lint');
    await tester.tap(find.byKey(const Key('copilot-edit-send')));
    await tester.pumpAndSettle();
    expect(service.sent, ['Corré npm run lint']);
  });

  testWidgets('on the iPhone, Delete deletes and Return asks', (tester) async {
    final keyboard = IosKeyboard(tester);
    final service = await showPanel(tester);
    await tester.tap(find.byKey(const Key('copilot-input')));
    await tester.pump();
    await keyboard.type('resumíx');
    await keyboard.delete();
    await keyboard.enter();
    await tester.pumpAndSettle();
    expect(service.asked, ['resumí']);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('a failure shows its message and retries the same request',
      (tester) async {
    final service = await showPanel(tester);
    service.failure = const CopilotFailure(CopilotFailureKind.notSignedIn);
    await tester.enterText(find.byKey(const Key('copilot-input')), 'resumí');
    await tester.tap(find.byKey(const Key('copilot-send')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('copilot-error')), findsOneWidget);
    expect(find.textContaining('no tiene sesión iniciada'), findsOneWidget);

    service.failure = null;
    await tester.tap(find.text('Reintentar'));
    await tester.pumpAndSettle();
    expect(service.asked, ['resumí', 'resumí']);
    expect(find.byKey(const Key('copilot-error')), findsNothing);
    expect(find.text('resumí'), findsOneWidget,
        reason: 'the retry does not repeat the request bubble');
  });

  testWidgets('Enter sends from a computer keyboard', (tester) async {
    final service = await showPanel(tester);
    await tester.enterText(find.byKey(const Key('copilot-input')), 'hola');
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pumpAndSettle();
    expect(service.asked, ['hola']);
  });

  testWidgets('the conversation survives closing and reopening the panel',
      (tester) async {
    final service = await showPanel(tester);
    await tester.tap(find.text('Resumime qué hizo'));
    await tester.pumpAndSettle();
    await tester.pumpWidget(const MaterialApp(home: SizedBox.shrink()));
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(body: CopilotPanel(target: target, service: service))));
    expect(find.text('El agente terminó.'), findsOneWidget);
  });
}
