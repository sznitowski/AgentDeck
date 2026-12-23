import 'dart:convert';

import 'package:agentdeck/core/domain/agents.dart';
import 'package:agentdeck/features/connections/application/ssh_connection_service.dart';
import 'package:agentdeck/features/connections/domain/ssh_models.dart';
import 'package:agentdeck/features/copilot/application/copilot_conversation.dart';
import 'package:agentdeck/features/copilot/application/copilot_service.dart';
import 'package:agentdeck/features/copilot/domain/copilot_models.dart';
import 'package:agentdeck/features/development/application/development_service.dart';
import 'package:agentdeck/features/development/application/development_session.dart';
import 'package:agentdeck/features/development/domain/agent_dialog.dart';
import 'package:agentdeck/features/development/domain/development_models.dart';
import 'package:flutter_test/flutter_test.dart';

class Call {
  Call(this.arguments, [this.input]);
  final List<String> arguments;
  final String? input;
}

/// Connection double that records commands and answers from [respond].
class FakeConnection implements SshConnectionService {
  FakeConnection({this.connectedProfileId = 'srv'});

  @override
  String? connectedProfileId;

  @override
  ConnectionState state = ConnectionState.connected;

  final calls = <Call>[];
  RemoteCommandResult Function(Call call) respond =
      (_) => const RemoteCommandResult(0, '', '');

  @override
  Future<RemoteCommandResult> runRemoteCommand(List<String> arguments,
      {Duration timeout = const Duration(seconds: 10)}) async {
    final call = Call(arguments);
    calls.add(call);
    return respond(call);
  }

  @override
  Future<RemoteCommandResult> runRemoteCommandWithInput(
      List<String> arguments, List<int> input,
      {Duration timeout = const Duration(seconds: 10)}) async {
    final call = Call(arguments, utf8.decode(input));
    calls.add(call);
    return respond(call);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

const session = 'ad_agent_claude_0123456789abcdef_8db8e436';
const target = CopilotTarget(
  serverId: 'srv',
  sessionName: session,
  workingDirectory: '/home/dev/repos/forja-back',
  agentName: 'Claude Code',
  providerId: 'claude',
);

// Screens as Claude Code 2.1.354 and Codex draw them in tmux.
const idleScreen = '  ni dura aquello que no fue golpeado.\n\n'
    '✻ Cooked for 5s · done 2:44 AM\n\n'
    '────────────────────────────────────────\n'
    '❯ Try "fix lint errors"\n'
    '────────────────────────────────────────\n'
    '  ⏵⏵ auto mode on (shift+tab to cycle) · ← for agents\n';

const busyScreen = '  la barra gris, sin alma y sin colores.\n\n'
    '────────────────────────────────────────\n'
    '❯ \n'
    '────────────────────────────────────────\n'
    '  ⏵⏵ auto mode on (shift+tab to cycle) · esc to interrupt · '
    '← for agents\n';

const trustScreen = '────────────────────────────────────────\n'
    ' Trust this folder?\n\n'
    ' /home/dev/repos/forja-back\n\n'
    ' Files here can run code without asking. Learn more\n\n'
    ' ❯ No, exit\n'
    '   Yes, I trust this folder\n\n'
    ' enter to confirm · esc to cancel\n';

String permissionScreen({int cursor = 0}) {
  String line(int index, String text) =>
      '${index == cursor ? ' ❯ ' : '   '}${index + 1}. $text\n';
  return '● Bash(npm test)\n\n'
      ' Bash command\n\n'
      '   npm test\n'
      '   Run the test suite\n\n'
      ' Do you want to proceed?\n'
      '${line(0, 'Yes')}'
      '${line(1, "Yes, and don't ask again for npm test commands in "
          '/home/dev/repos/forja-back')}'
      '${line(2, 'No, and tell Claude what to do differently (esc)')}';
}

const codexScreen = '  Would you like to run the following command?\n\n'
    '  \$ npm test\n\n'
    '› 1. Yes, proceed\n'
    "  2. Yes, and don't ask again for this command\n"
    '  3. No, and tell Codex what to do differently esc\n';

String observeJson({
  String screen = idleScreen,
  String? status = 'idle',
  List<Map<String, String>> entries = const [],
  String? turn,
}) =>
    jsonEncode({
      'screen': screen,
      if (status != null) 'status': status,
      'entries': entries,
      if (turn != null) 'turn': turn,
    });

const finishedTurn = [
  {'k': 'owner', 't': 'Agregá /health'},
  {'k': 'tool', 'n': 'Bash', 't': 'npm test'},
  {'k': 'result', 't': '12 passing'},
  {'k': 'agent', 't': 'Listo: agregué /health y pasan los tests.'},
];

bool isProgram(Call call, String mode) =>
    call.arguments.length >= 3 &&
    call.arguments[0] == 'python3' &&
    call.arguments[1] == '-' &&
    call.arguments[2] == mode;

void main() {
  group('parseAgentDialog', () {
    test('reads Claude Code trust prompt, unnumbered with a key hint', () {
      final dialog = parseAgentDialog(trustScreen)!;
      expect(dialog.question, 'Trust this folder?');
      expect(dialog.options.map((option) => option.label),
          ['No, exit', 'Yes, I trust this folder']);
      expect(dialog.selected, 0);
      expect(dialog.hint, 'enter to confirm · esc to cancel');
      expect(dialog.context, contains('/home/dev/repos/forja-back'));
      expect(dialog.context, isNot(contains('Trust this folder?')));
    });

    test('reads a numbered permission prompt and its command', () {
      final dialog = parseAgentDialog(permissionScreen())!;
      expect(dialog.question, 'Do you want to proceed?');
      expect(dialog.options.map((option) => option.label), [
        'Yes',
        "Yes, and don't ask again for npm test commands in "
            '/home/dev/repos/forja-back',
        'No, and tell Claude what to do differently',
      ]);
      expect(dialog.options.map((option) => option.number), [1, 2, 3]);
      expect(dialog.selected, 0);
      expect(dialog.context, contains('npm test'));
      expect(dialog.widensPermissions(0), isFalse);
      expect(dialog.widensPermissions(1), isTrue);
      expect(dialog.widensPermissions(2), isFalse);
    });

    test('follows the selection cursor', () {
      expect(parseAgentDialog(permissionScreen(cursor: 2))!.selected, 2);
      final moved = parseAgentDialog(permissionScreen(cursor: 1))!;
      expect(moved.selected, 1);
      expect(moved.signature, parseAgentDialog(permissionScreen())!.signature);
    });

    test('reads a Codex approval', () {
      final dialog = parseAgentDialog(codexScreen)!;
      expect(dialog.question, 'Would you like to run the following command?');
      expect(dialog.options.last.label,
          'No, and tell Codex what to do differently');
      expect(dialog.options, hasLength(3));
    });

    test('reads boxed dialogs and joins wrapped choices', () {
      const boxed = '╭──────────────────────────────────────╮\n'
          '│ Do you want to make this edit?       │\n'
          '│ ❯ 1. Yes                             │\n'
          "│   2. Yes, and don't ask again this   │\n"
          '│      session                         │\n'
          '│   3. No                              │\n'
          '╰──────────────────────────────────────╯\n';
      final dialog = parseAgentDialog(boxed)!;
      expect(dialog.question, 'Do you want to make this edit?');
      expect(dialog.options.map((option) => option.label),
          ['Yes', "Yes, and don't ask again this session", 'No']);
      expect(dialog.widensPermissions(1), isTrue);
    });

    test('the idle and working screens show no question', () {
      expect(parseAgentDialog(idleScreen), isNull);
      expect(parseAgentDialog(busyScreen), isNull);
      expect(parseAgentDialog(''), isNull);
    });

    test('a numbered draft in the prompt box is not a question', () {
      const draft = 'Listo.\n\n'
          '────────────────────────────────────────\n'
          '❯ 1. Arreglá el login\n'
          '  2. Corré los tests\n'
          '────────────────────────────────────────\n'
          '  ⏵⏵ auto mode on (shift+tab to cycle)\n';
      expect(parseAgentDialog(draft), isNull);
    });

    test('an earlier prompt in the scrollback is not a question', () {
      const history = '❯ 1. Arreglá el login\n'
          '  2. Corré los tests\n\n'
          '● Listo, arreglé el login y pasan los tests.\n\n'
          '────────────────────────────────────────\n'
          '❯ \n'
          '────────────────────────────────────────\n';
      expect(parseAgentDialog(history), isNull);
    });

    test('unnumbered choices need a key hint, numbers must start at 1', () {
      const noHint = ' Pick one?\n ❯ Alpha\n   Beta\n';
      expect(parseAgentDialog(noHint), isNull);
      const fromTwo = ' Pick one?\n ❯ 2. Alpha\n   3. Beta\n';
      expect(parseAgentDialog(fromTwo), isNull);
    });
  });

  group('observations', () {
    test('parse the observe reply and tell the agent state', () {
      final working = parseObservation(
          jsonDecode(observeJson(screen: busyScreen, status: 'busy'))
              as Map<String, dynamic>);
      expect(working.state, DevAgentState.working);

      final asking = parseObservation(
          jsonDecode(observeJson(screen: permissionScreen(), status: 'idle'))
              as Map<String, dynamic>);
      expect(asking.state, DevAgentState.needsAnswer);
      expect(asking.dialog, isNotNull);
      expect(asking.agentFinishedTurn, isFalse);

      final done = parseObservation(
          jsonDecode(observeJson(entries: finishedTurn, turn: 'uuid-4'))
              as Map<String, dynamic>);
      expect(done.state, DevAgentState.ready);
      expect(done.entries.map((entry) => entry.kind), [
        DevFeedKind.owner,
        DevFeedKind.tool,
        DevFeedKind.result,
        DevFeedKind.agent,
      ]);
      expect(done.entries[1].title, 'Bash');
      expect(done.turnKey, 'uuid-4');
      expect(done.agentFinishedTurn, isTrue);
    });

    test('a waiting shell prompt that cannot be read still needs an answer',
        () {
      final observation =
          parseObservation({'screen': '[WAITING_USER] Approve command? [y/n]'});
      expect(observation.dialog, isNull);
      expect(observation.state, DevAgentState.needsAnswer);
      expect(observation.claudeStatus, isNull);
    });

    test('provider ids come from the session name', () {
      expect(providerOfSession(session), 'claude');
      expect(providerOfSession('ad_agent_fake-agent_p1_0001'), 'fake-agent');
      expect(providerOfSession('ad_0123456789abcdef'), 'generic');
      expect(providerLabel('codex'), 'OpenAI Codex');
    });
  });

  group('DevelopmentService', () {
    late FakeConnection connection;
    late DevelopmentService service;
    late List<Duration> delays;

    setUp(() {
      connection = FakeConnection();
      delays = [];
      service = DevelopmentService(
          connection: connection,
          delay: (duration) async => delays.add(duration));
    });

    test('lists agent sessions with the program on stdin', () async {
      connection.respond = (call) => RemoteCommandResult(
          0,
          jsonEncode({
            'sessions': [
              {
                'name': 'ad_agent_codex_p1_0001',
                'path': '/home/dev/repos/api',
                'activity': 100,
                'attached': 0
              },
              {
                'name': session,
                'path': '/home/dev',
                'cwd': '/home/dev/repos/forja-back',
                'activity': 200,
                'attached': 1,
                'status': 'busy'
              },
              {'name': 'bad name; rm -rf /', 'path': '/', 'activity': 300},
            ]
          }),
          '');
      final sessions = await service.listSessions('srv');
      expect(isProgram(connection.calls.single, 'list'), isTrue);
      expect(connection.calls.single.input, developmentProgram);
      expect(sessions.map((item) => item.name),
          [session, 'ad_agent_codex_p1_0001']);
      expect(sessions.first.path, '/home/dev/repos/forja-back');
      expect(sessions.first.providerId, 'claude');
      expect(sessions.first.claudeStatus, 'busy');
      expect(sessions.first.attachedClients, 1);
      expect(sessions.last.providerId, 'codex');
      expect(sessions.last.runsClaude, isFalse);
    });

    test('the program keeps to the SSH limits and opens only session files',
        () {
      expect(utf8.encode(developmentProgram).length,
          lessThan(maxRemoteInputBytes));
      expect(developmentProgram, contains('"sessions", "*.json"'));
      expect(developmentProgram, isNot(contains('credentials')));
      expect(developmentProgram, isNot(contains('.key')));
      expect(developmentProgram, contains('BUDGET = 56000'));
    });

    test('maps server failures', () async {
      Future<DevFailureKind> kindOf(RemoteCommandResult result) async {
        connection.respond = (_) => result;
        try {
          await service.observe(target);
        } on DevFailure catch (failure) {
          return failure.kind;
        }
        fail('expected a failure');
      }

      expect(await kindOf(const RemoteCommandResult(3, '', '')),
          DevFailureKind.sessionGone);
      expect(await kindOf(const RemoteCommandResult(127, '', '')),
          DevFailureKind.noPython);
      expect(await kindOf(const RemoteCommandResult(0, 'not json', '')),
          DevFailureKind.badReply);

      connection.connectedProfileId = 'other';
      connection.calls.clear();
      await expectLater(
          service.listSessions('srv'), throwsA(isA<DevFailure>()));
      expect(connection.calls, isEmpty);
    });

    test('answers with arrow keys, checks the selection, then presses Enter',
        () async {
      var cursor = 0;
      connection.respond = (call) {
        if (call.arguments[1] == 'capture-pane') {
          return RemoteCommandResult(0, permissionScreen(cursor: cursor), '');
        }
        if (call.arguments[1] == 'send-keys' && call.arguments.last == 'Down') {
          cursor = 2;
        }
        return const RemoteCommandResult(0, '', '');
      };
      final dialog = parseAgentDialog(permissionScreen())!;
      await service.answerDialog(target, dialog, 2);

      final keys = connection.calls
          .where((call) => call.arguments[1] == 'send-keys')
          .map((call) => call.arguments.sublist(4))
          .toList();
      expect(keys, [
        ['Down', 'Down'],
        ['Enter'],
      ]);
      for (final call in connection.calls) {
        expect(call.arguments.any((part) => RegExp(r'^\d$').hasMatch(part)),
            isFalse);
        if (call.arguments[1] == 'send-keys') {
          expect(call.arguments.sublist(2, 4), ['-t', '=$session:']);
        }
      }
      expect(delays, isNotEmpty);
    });

    test('the current choice is confirmed with Enter alone', () async {
      connection.respond = (call) => call.arguments[1] == 'capture-pane'
          ? const RemoteCommandResult(0, trustScreen, '')
          : const RemoteCommandResult(0, '', '');
      await service.answerDialog(target, parseAgentDialog(trustScreen)!, 0);
      expect(
          connection.calls
              .where((call) => call.arguments[1] == 'send-keys')
              .map((call) => call.arguments.last),
          ['Enter']);
    });

    test('nothing is sent when the question changed', () async {
      connection.respond = (call) => call.arguments[1] == 'capture-pane'
          ? const RemoteCommandResult(0, trustScreen, '')
          : const RemoteCommandResult(0, '', '');
      await expectLater(
          service.answerDialog(
              target, parseAgentDialog(permissionScreen())!, 0),
          throwsA(isA<DevFailure>().having((failure) => failure.kind, 'kind',
              DevFailureKind.dialogChanged)));
      expect(connection.calls.where((call) => call.arguments[1] == 'send-keys'),
          isEmpty);
    });

    test('Enter is not sent when the selection does not land', () async {
      connection.respond = (call) => call.arguments[1] == 'capture-pane'
          ? RemoteCommandResult(0, permissionScreen(), '')
          : const RemoteCommandResult(0, '', '');
      await expectLater(
          service.answerDialog(
              target, parseAgentDialog(permissionScreen())!, 1),
          throwsA(isA<DevFailure>().having(
              (failure) => failure.kind, 'kind', DevFailureKind.selectFailed)));
      expect(
          connection.calls
              .where((call) => call.arguments[1] == 'send-keys')
              .map((call) => call.arguments.last),
          ['Down']);
    });

    test('stop sends Escape only while the agent works', () async {
      var reply = observeJson(screen: busyScreen, status: 'busy');
      connection.respond = (call) => isProgram(call, 'observe')
          ? RemoteCommandResult(0, reply, '')
          : const RemoteCommandResult(0, '', '');
      await service.interrupt(target);
      expect(connection.calls.last.arguments,
          ['tmux', 'send-keys', '-t', '=$session:', 'Escape']);

      connection.calls.clear();
      reply = observeJson(screen: permissionScreen(), status: 'busy');
      await expectLater(service.interrupt(target), throwsA(isA<DevFailure>()));
      expect(connection.calls.where((call) => call.arguments[1] == 'send-keys'),
          isEmpty);
    });
  });

  group('DevelopmentSession', () {
    late FakeDevelopmentService service;
    late FakeCopilot copilot;
    late DevelopmentSession devSession;

    setUp(() {
      CopilotConversation.resetAll();
      DevelopmentSession.resetAll();
      service = FakeDevelopmentService();
      copilot = FakeCopilot();
      devSession = DevelopmentSession(
          service: service, copilot: copilot, target: target);
    });

    tearDown(() => devSession.dispose());

    Future<void> settle() => Future<void>.delayed(Duration.zero);

    test('asks the supervisor once per finished turn', () async {
      service.next = parseObservation(
          jsonDecode(observeJson(entries: finishedTurn, turn: 'turn-1'))
              as Map<String, dynamic>);
      await devSession.refresh();
      await settle();
      expect(copilot.asked, [devAutoRequest]);
      expect(devSession.conversation.messages.last.choices, hasLength(2));

      await devSession.refresh();
      await settle();
      expect(copilot.asked, hasLength(1));

      // A new session object for the same agent does not ask again.
      final again = DevelopmentSession(
          service: service, copilot: copilot, target: target);
      await again.refresh();
      await settle();
      expect(copilot.asked, hasLength(1));
      again.dispose();

      service.next = parseObservation(
          jsonDecode(observeJson(entries: finishedTurn, turn: 'turn-2'))
              as Map<String, dynamic>);
      await devSession.refresh();
      await settle();
      expect(copilot.asked, hasLength(2));
    });

    test('does not ask while the agent works, asks, or when turned off',
        () async {
      service.next = parseObservation(jsonDecode(observeJson(
          screen: busyScreen,
          status: 'busy',
          entries: finishedTurn,
          turn: 't1')) as Map<String, dynamic>);
      await devSession.refresh();
      service.next = parseObservation(jsonDecode(observeJson(
          screen: permissionScreen(),
          entries: finishedTurn,
          turn: 't2')) as Map<String, dynamic>);
      await devSession.refresh();
      await settle();
      expect(copilot.asked, isEmpty);

      devSession.autoPropose = false;
      service.next = parseObservation(
          jsonDecode(observeJson(entries: finishedTurn, turn: 't3'))
              as Map<String, dynamic>);
      await devSession.refresh();
      await settle();
      expect(copilot.asked, isEmpty);

      await devSession.propose();
      expect(copilot.asked, [devManualRequest]);
    });

    test('answers, sends and reports failures in Desarrollo terms', () async {
      service.next = parseObservation(
          jsonDecode(observeJson(screen: permissionScreen()))
              as Map<String, dynamic>);
      await devSession.refresh();
      expect(await devSession.answer(1), isNull);
      expect(service.answered, [1]);

      copilot.failure =
          const CopilotFailure(CopilotFailureKind.awaitingApproval);
      final message = await devSession.sendPrompt('Corré los tests');
      expect(message, contains('respondas su pregunta'));

      copilot.failure = null;
      expect(await devSession.sendPrompt('Corré los tests'), isNull);
      expect(copilot.sent, ['Corré los tests']);
    });

    test('shows a failure to read the session', () async {
      service.failure = const DevFailure(DevFailureKind.sessionGone);
      await devSession.refresh();
      expect(devSession.error, devFailureMessage(DevFailureKind.sessionGone));
      expect(devSession.observation, isNull);
    });
  });
}

class FakeDevelopmentService implements DevelopmentService {
  DevObservation next = const DevObservation(screen: '');
  DevFailure? failure;
  final answered = <int>[];

  @override
  SshConnectionService get connection => throw UnimplementedError();

  @override
  Future<DevObservation> observe(CopilotTarget target) async {
    final error = failure;
    if (error != null) throw error;
    return next;
  }

  @override
  Future<void> answerDialog(
          CopilotTarget target, AgentDialog dialog, int option) async =>
      answered.add(option);

  @override
  Future<void> interrupt(CopilotTarget target) async {}

  @override
  Future<List<DevSessionInfo>> listSessions(String serverId) async => [];
}

class FakeCopilot implements CopilotService {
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
    return const CopilotMessage(CopilotRole.copilot, 'Agregó /health.',
        options: [
          CopilotOption('Agregá tests para /health', title: 'Tests'),
          CopilotOption('Documentá /health en el README', title: 'Docs'),
        ]);
  }

  @override
  Future<void> sendToAgent(CopilotTarget target, String prompt) async {
    final error = failure;
    if (error != null) throw error;
    sent.add(prompt);
  }
}
