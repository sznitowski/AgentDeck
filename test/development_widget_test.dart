import 'dart:async';

import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/core/domain/profiles.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/copilot/application/copilot_conversation.dart';
import 'package:agentdeck/features/copilot/application/copilot_service.dart';
import 'package:agentdeck/features/copilot/domain/copilot_models.dart';
import 'package:agentdeck/features/development/application/development_service.dart';
import 'package:agentdeck/features/development/application/development_session.dart';
import 'package:agentdeck/features/development/domain/agent_dialog.dart';
import 'package:agentdeck/features/development/domain/development_models.dart';
import 'package:agentdeck/features/development/presentation/development_page.dart';
import 'package:agentdeck/features/development/presentation/development_session_page.dart';
import 'package:agentdeck/features/projects/domain/project_profile_repository.dart';
import 'package:agentdeck/features/servers/domain/server_profile_repository.dart';
import 'package:flutter/material.dart' hide ConnectionState;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/ios_keyboard.dart';

const server = ServerProfile(
    id: 'srv',
    name: 'Forja VPS',
    host: 'vps.example',
    username: 'dev',
    credentialId: 'cred');

const session = 'ad_agent_claude_0123456789abcdef_8db8e436';
const target = CopilotTarget(
  serverId: 'srv',
  sessionName: session,
  workingDirectory: '/home/dev/repos/forja-back',
  agentName: 'Claude Code',
  providerId: 'claude',
);

const permissionScreen = ' Bash command\n\n'
    '   npm test\n\n'
    ' Do you want to proceed?\n'
    ' ❯ 1. Yes\n'
    "   2. Yes, and don't ask again for npm test commands\n"
    '   3. No, and tell Claude what to do differently (esc)\n';

const feed = [
  DevFeedEntry(DevFeedKind.owner, 'Agregá /health'),
  DevFeedEntry(DevFeedKind.tool, 'npm test', title: 'Bash'),
  DevFeedEntry(DevFeedKind.result, '12 passing'),
  DevFeedEntry(DevFeedKind.agent, 'Listo: agregué /health.'),
];

class FakeConnection implements SshConnectionService {
  FakeConnection({this.connectedProfileId});

  final controller = StreamController<ConnectionState>.broadcast();

  @override
  String? connectedProfileId;

  @override
  ConnectionState get state => connectedProfileId == null
      ? ConnectionState.disconnected
      : ConnectionState.connected;

  @override
  Stream<ConnectionState> get states => controller.stream;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class FakeDevelopmentService implements DevelopmentService {
  FakeDevelopmentService(this.observation);

  DevObservation observation;
  List<DevSessionInfo> sessions = [];
  final answered = <int>[];
  int interrupts = 0;

  @override
  final SshConnectionService connection =
      FakeConnection(connectedProfileId: 'srv');

  @override
  Future<DevObservation> observe(CopilotTarget target) async => observation;

  @override
  Future<void> answerDialog(
          CopilotTarget target, AgentDialog dialog, int option) async =>
      answered.add(option);

  @override
  Future<void> interrupt(CopilotTarget target) async => interrupts++;

  @override
  Future<List<DevSessionInfo>> listSessions(String serverId) async => sessions;
}

class FakeCopilot implements CopilotService {
  final asked = <String>[];
  final sent = <String>[];

  @override
  SshConnectionService get connection => throw UnimplementedError();

  @override
  Future<CopilotContext> readAgent(CopilotTarget target) async =>
      const CopilotContext(screen: '');

  @override
  Future<CopilotMessage> ask(CopilotTarget target, List<CopilotMessage> history,
      String request) async {
    asked.add(request);
    return const CopilotMessage(CopilotRole.copilot, 'Agregó /health y pasan.',
        options: [
          CopilotOption('Agregá tests para /health', title: 'Tests'),
          CopilotOption('Documentá /health en el README', title: 'Docs'),
        ]);
  }

  @override
  Future<void> sendToAgent(CopilotTarget target, String prompt) async =>
      sent.add(prompt);
}

class MemoryServers implements ServerProfileRepository {
  MemoryServers(this.items);
  final List<ServerProfile> items;
  @override
  Future<List<ServerProfile>> all() async => items;
  @override
  Future<ServerProfile?> find(String id) async =>
      items.where((item) => item.id == id).firstOrNull;
  @override
  Future<void> save(ServerProfile profile) async => items.add(profile);
  @override
  Future<void> delete(String id) async =>
      items.removeWhere((item) => item.id == id);
}

class MemoryProjects implements ProjectProfileRepository {
  MemoryProjects(this.items);
  final List<ProjectProfile> items;
  @override
  Future<List<ProjectProfile>> all() async => items;
  @override
  Future<ProjectProfile?> find(String id) async =>
      items.where((item) => item.id == id).firstOrNull;
  @override
  Future<List<ProjectProfile>> findByServer(String serverId) async =>
      items.where((item) => item.serverId == serverId).toList();
  @override
  Future<void> save(ProjectProfile profile) async => items.add(profile);
  @override
  Future<void> delete(String id) async =>
      items.removeWhere((item) => item.id == id);
}

void usePhone(WidgetTester tester) {
  tester.view.physicalSize = const Size(390, 844);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Future<(FakeDevelopmentService, FakeCopilot)> openSession(
    WidgetTester tester, DevObservation observation,
    {ServerProfile profile = server}) async {
  CopilotConversation.resetAll();
  DevelopmentSession.resetAll();
  usePhone(tester);
  final service = FakeDevelopmentService(observation);
  final copilot = FakeCopilot();
  await tester.pumpWidget(MaterialApp(
    home: DevelopmentSessionPage(
      server: profile,
      target: target,
      title: 'forja-back',
      service: service,
      copilot: copilot,
      interval: const Duration(hours: 1),
    ),
  ));
  await tester.pump();
  await tester.pump();
  return (service, copilot);
}

Future<void> closePage(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox.shrink());
}

void main() {
  testWidgets('shows the conversation and answers a question with a tap',
      (tester) async {
    final (service, _) = await openSession(
        tester,
        DevObservation(
            screen: permissionScreen,
            claudeStatus: 'idle',
            entries: feed,
            turnKey: 't1',
            dialog: parseAgentDialog(permissionScreen)));

    expect(find.text('Te está preguntando algo'), findsOneWidget);
    expect(find.text('Do you want to proceed?'), findsOneWidget);

    await tester.tap(find.byKey(const Key('dev-dialog-option-0')));
    await tester.pump();
    expect(service.answered, [0]);

    // The conversation sits above the question.
    await tester.dragUntilVisible(find.text('Listo: agregué /health.'),
        find.byKey(const Key('dev-feed')), const Offset(0, 200));
    expect(find.text('Bash · npm test'), findsOneWidget);
    expect(find.text('Agregá /health'), findsOneWidget);
    await closePage(tester);
  });

  testWidgets('a choice that widens permissions asks for confirmation',
      (tester) async {
    final (service, _) = await openSession(
        tester,
        DevObservation(
            screen: permissionScreen,
            claudeStatus: 'idle',
            dialog: parseAgentDialog(permissionScreen)));

    await tester.tap(find.byKey(const Key('dev-dialog-option-1')));
    await tester.pumpAndSettle();
    expect(find.text('¿Confirmás esta respuesta?'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await tester.pumpAndSettle();
    expect(service.answered, isEmpty);

    await tester.tap(find.byKey(const Key('dev-dialog-option-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('dev-confirm-answer')));
    await tester.pumpAndSettle();
    expect(service.answered, [1]);
    await closePage(tester);
  });

  testWidgets('on a production server every answer is confirmed',
      (tester) async {
    const production = ServerProfile(
        id: 'srv',
        name: 'Prod',
        host: 'prod.example',
        username: 'dev',
        credentialId: 'cred',
        environment: Environment.production);
    final (service, _) = await openSession(
        tester,
        DevObservation(
            screen: permissionScreen,
            dialog: parseAgentDialog(permissionScreen)),
        profile: production);
    await tester.tap(find.byKey(const Key('dev-dialog-option-0')));
    await tester.pumpAndSettle();
    expect(find.textContaining('producción'), findsOneWidget);
    await tester.tap(find.byKey(const Key('dev-confirm-answer')));
    await tester.pumpAndSettle();
    expect(service.answered, [0]);
    await closePage(tester);
  });

  testWidgets('the supervisor proposes options after a turn; one tap sends',
      (tester) async {
    final (_, copilot) = await openSession(
        tester,
        const DevObservation(
            screen: '', claudeStatus: 'idle', entries: feed, turnKey: 't1'));
    await tester.pump();
    await tester.pump();
    expect(copilot.asked, [devAutoRequest]);
    expect(find.text('Agregó /health y pasan.'), findsOneWidget);
    expect(find.text('Opción 1 · Tests'), findsOneWidget);
    expect(find.text('Opción 2 · Docs'), findsOneWidget);
    expect(copilot.sent, isEmpty);

    await tester.tap(find.byKey(const Key('dev-send-option-1')));
    await tester.pump();
    await tester.pump();
    expect(copilot.sent, ['Documentá /health en el README']);
    expect(
        find.descendant(
            of: find.byKey(const Key('dev-send-option-1')),
            matching: find.text('Enviado')),
        findsOneWidget);
    await closePage(tester);
  });

  testWidgets('the box sends text to the agent or asks the copilot',
      (tester) async {
    final (_, copilot) = await openSession(
        tester, const DevObservation(screen: 'listo', claudeStatus: 'idle'));
    await tester.enterText(find.byKey(const Key('dev-input')), 'Corré lint');
    await tester.tap(find.byKey(const Key('dev-send')));
    await tester.pump();
    await tester.pump();
    expect(copilot.sent, ['Corré lint']);

    await tester.enterText(
        find.byKey(const Key('dev-input')), '¿Qué conviene ahora?');
    await tester.tap(find.byKey(const Key('dev-ask')));
    await tester.pump();
    await tester.pump();
    expect(copilot.asked, ['¿Qué conviene ahora?']);
    await closePage(tester);
  });

  testWidgets('on the iPhone, Delete deletes and Return sends', (tester) async {
    final keyboard = IosKeyboard(tester);
    final (_, copilot) = await openSession(
        tester, const DevObservation(screen: 'listo', claudeStatus: 'idle'));
    await tester.tap(find.byKey(const Key('dev-input')));
    await tester.pump();
    expect(keyboard.visible, isTrue);
    await keyboard.type('Corré linr');
    await keyboard.delete();
    await keyboard.type('t');
    await keyboard.enter();
    await tester.pump();
    expect(copilot.sent, ['Corré lint']);
    expect(keyboard.text, isEmpty);
    expect(keyboard.visible, isTrue, reason: 'ready for the next message');
    await keyboard.type('Y los tests');
    await keyboard.enter();
    await tester.pump();
    expect(copilot.sent, ['Corré lint', 'Y los tests']);
    await closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.iOS));

  testWidgets('on a computer Enter sends and Shift+Enter does not',
      (tester) async {
    final (_, copilot) = await openSession(
        tester, const DevObservation(screen: 'listo', claudeStatus: 'idle'));
    await tester.enterText(find.byKey(const Key('dev-input')), 'Corré lint');
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    await tester.pump();
    expect(copilot.sent, isEmpty);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    await tester.pump();
    expect(copilot.sent, ['Corré lint']);
    await closePage(tester);
  }, variant: TargetPlatformVariant.only(TargetPlatform.windows));

  testWidgets('stop asks first and then sends Escape', (tester) async {
    final (service, _) = await openSession(
        tester,
        const DevObservation(
            screen: '… esc to interrupt', claudeStatus: 'busy'));
    expect(find.text('Trabajando…'), findsOneWidget);
    await tester.tap(find.byKey(const Key('dev-interrupt')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    await tester.tap(find.byKey(const Key('dev-confirm-interrupt')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(service.interrupts, 1);
    await closePage(tester);
  });

  group('Desarrollo tab', () {
    testWidgets('without servers it offers to receive the configuration',
        (tester) async {
      usePhone(tester);
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DevelopmentPage(
            connection: FakeConnection(),
            servers: MemoryServers([]),
            projects: MemoryProjects([]),
            openServers: () {},
          ),
        ),
      ));
      await tester.pump();
      expect(find.byKey(const Key('dev-welcome')), findsOneWidget);
      expect(find.text('Agregar un servidor a mano'), findsOneWidget);
      await closePage(tester);
    });

    testWidgets('lists the server agents by project and opens one',
        (tester) async {
      CopilotConversation.resetAll();
      DevelopmentSession.resetAll();
      usePhone(tester);
      final service = FakeDevelopmentService(
          const DevObservation(screen: 'listo', claudeStatus: 'idle'))
        ..sessions = const [
          DevSessionInfo(
              name: session,
              path: '/home/dev/repos/forja-back/',
              providerId: 'claude',
              claudeStatus: 'busy'),
          DevSessionInfo(
              name: 'ad_agent_codex_p9_0001',
              path: '/home/dev/repos/otro',
              providerId: 'codex'),
        ];
      await tester.pumpWidget(MaterialApp(
        home: Scaffold(
          body: DevelopmentPage(
            connection: FakeConnection(connectedProfileId: 'srv'),
            servers: MemoryServers([server]),
            projects: MemoryProjects([
              const ProjectProfile(
                id: 'p1',
                name: 'Forja Back',
                serverId: 'srv',
                workingDirectory: '/home/dev/repos/forja-back',
                environment: Environment.development,
                executionPolicy:
                    ExecutionPolicy(environment: Environment.development),
              ),
            ]),
            service: service,
            copilot: FakeCopilot(),
          ),
        ),
      ));
      await tester.pump();
      await tester.pump();
      expect(find.text('Conectado'), findsOneWidget);
      expect(find.text('Forja Back'), findsOneWidget);
      expect(find.textContaining('Claude Code · Trabajando'), findsOneWidget);
      expect(find.text('otro'), findsOneWidget);
      expect(find.textContaining('OpenAI Codex'), findsOneWidget);

      await tester.tap(find.text('Forja Back'));
      await tester.pumpAndSettle();
      expect(find.byType(DevelopmentSessionPage), findsOneWidget);
      expect(find.text('Listo para el próximo pedido'), findsOneWidget);
      await closePage(tester);
    });
  });
}
