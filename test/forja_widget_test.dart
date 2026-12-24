import 'dart:io';

import 'package:agentdeck/app/agentdeck_app.dart';
import 'package:agentdeck/app/agentdeck_theme.dart';
import 'package:agentdeck/app/app_services.dart';
import 'package:agentdeck/features/connections/infrastructure/platform_secure_credential_store.dart';
import 'package:agentdeck/features/forja/domain/forja_api.dart';
import 'package:agentdeck/features/forja/domain/forja_models.dart';
import 'package:agentdeck/features/forja/presentation/forja_page.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/forja_fakes.dart';

class _MemorySecrets implements SecretValueBackend {
  final values = <String, String>{};
  @override
  Future<void> write(String key, String value) async => values[key] = value;
  @override
  Future<String?> read(String key) async => values[key];
  @override
  Future<void> delete(String key) async => values.remove(key);
}

void main() {
  late FakeForjaApi api;

  setUp(() => api = FakeForjaApi());

  void iPhone(WidgetTester tester) {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  /// Bounded: an agent at work animates forever.
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 8; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  Future<void> open(WidgetTester tester, {bool configured = true}) async {
    iPhone(tester);
    await tester.pumpWidget(MaterialApp(
        theme: agentDeckTheme(),
        home: ForjaPage(service: forjaService(api, configured: configured))));
    await settle(tester);
  }

  Future<void> tap(WidgetTester tester, String key) async {
    final target = find.byKey(Key(key));
    await tester.ensureVisible(target);
    await tester.pump();
    await tester.tap(target);
    await settle(tester);
  }

  testWidgets('without configuration it asks for the address and the token',
      (tester) async {
    await open(tester, configured: false);
    expect(find.byKey(const Key('forja-welcome')), findsOneWidget);
    expect(api.calls, isEmpty);

    await tap(tester, 'forja-configure');
    await tap(tester, 'forja-save');
    expect(find.textContaining('Escribí una dirección'), findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('forja-address')), 'forja.red-prueba.ts.net');
    await tap(tester, 'forja-save');
    expect(find.text('Falta el token.'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('forja-token')), 'forja_x');
    expect(
        tester
            .widget<TextField>(find.byKey(const Key('forja-token')))
            .obscureText,
        isTrue);
    await tap(tester, 'forja-save');
    expect(find.text('Conectado a Forja.'), findsOneWidget);
    expect(find.text('forja_x'), findsNothing);

    await tester.pageBack();
    await settle(tester);
    expect(find.text('Café Aurora'), findsOneWidget);
  });

  testWidgets('forgetting Forja removes it from the device', (tester) async {
    await open(tester);
    await tap(tester, 'forja-settings');
    await tap(tester, 'forja-forget');
    await tap(tester, 'forja-forget-confirm');
    await tester.pageBack();
    await settle(tester);
    expect(find.byKey(const Key('forja-welcome')), findsOneWidget);
  });

  testWidgets('a read-only token is explained', (tester) async {
    api.tokenScope = 'read';
    await open(tester);
    await tap(tester, 'forja-settings');
    await tap(tester, 'forja-save');
    expect(find.textContaining('solo lectura'), findsOneWidget);
  });

  testWidgets('shows which projects have an agent at work, live',
      (tester) async {
    await open(tester);
    expect(find.text('Landing'), findsOneWidget);
    api.replaceTask(forjaTask('t1'));
    api.push(const ForjaEvent(id: 1, type: 'task.updated', projectId: 'p1'));
    await settle(tester);
    expect(find.text('Agente: trabajando'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(api.openStreams, 0);
  });

  testWidgets('says why it cannot connect and recovers', (tester) async {
    api.failure = const ForjaFailure(ForjaFailureKind.unreachable);
    await open(tester);
    expect(find.textContaining('Tailscale'), findsOneWidget);
    api.failure = null;
    await tap(tester, 'forja-retry');
    expect(find.text('Café Aurora'), findsOneWidget);
    expect(find.byKey(const Key('forja-error')), findsNothing);
  });

  testWidgets('creates a project from a template, blank and from Git',
      (tester) async {
    await open(tester);
    await tap(tester, 'forja-new-project');
    await tap(tester, 'forja-create-project');
    expect(find.text('Escribí un nombre.'), findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('forja-project-name')), 'Mi sitio');
    await tap(tester, 'forja-create-project');
    // The first template that works right away is the default.
    expect(api.createdFrom!.toJson(), {'type': 'template', 'id': 'landing'});
    expect(api.createdKind, 'landing');
    expect(find.byKey(const Key('forja-goal')), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    expect(find.text('Mi sitio'), findsOneWidget);

    await tap(tester, 'forja-new-project');
    await tester.enterText(find.byKey(const Key('forja-project-name')), 'Repo');
    await tap(tester, 'forja-source-git');
    await tap(tester, 'forja-create-project');
    expect(find.text('Escribí la dirección del repositorio.'), findsOneWidget);
    await tester.ensureVisible(find.byKey(const Key('forja-project-url')));
    await tester.enterText(find.byKey(const Key('forja-project-url')),
        'https://github.com/usuario/sitio');
    await tap(tester, 'forja-create-project');
    expect(api.createdFrom!.toJson(),
        {'type': 'git', 'url': 'https://github.com/usuario/sitio'});
  });

  testWidgets('asks the agent, follows it, reviews and goes back',
      (tester) async {
    await open(tester);
    await tap(tester, 'forja-project-p1');
    await tester.enterText(
        find.byKey(const Key('forja-goal')), 'Una portada con horarios');
    await tester.pump();
    await tap(tester, 'forja-send');
    // The real agent is the default, not the test one.
    expect(api.calls, contains('createTask:claude-code'));

    expect(find.text('Trabajando'), findsOneWidget);
    expect(find.text('Una portada con horarios'), findsOneWidget);
    api.push(const ForjaEvent(
        id: 1,
        type: 'task.log',
        taskId: 't1',
        data: {'level': 'tool', 'message': 'Escribir index.html'}));
    await settle(tester);
    expect(find.text('Escribir index.html'), findsOneWidget);
    expect(find.byKey(const Key('forja-review')), findsNothing);

    api.replaceTask(forjaTask('t1',
        status: ForjaTaskStatus.succeeded,
        hasChanges: true,
        summary: 'Hice la portada.'));
    api.push(const ForjaEvent(id: 2, type: 'task.updated', taskId: 't1'));
    await settle(tester);
    expect(find.text('Terminada'), findsOneWidget);
    expect(find.text('Hice la portada.'), findsOneWidget);
    expect(find.byKey(const Key('forja-cancel')), findsNothing);

    api.diffText = 'diff --git a/index.html b/index.html\n--- /dev/null\n'
        '+++ b/index.html\n@@ -0,0 +1 @@\n+<h1>Hola</h1>\n';
    await tap(tester, 'forja-review');
    expect(find.text('index.html'), findsOneWidget);
    expect(find.text('<h1>Hola</h1>'), findsOneWidget);
    await tester.tap(find.text('index.html'));
    await settle(tester);
    expect(find.text('<h1>Hola</h1>'), findsNothing);
    await tester.pageBack();
    await settle(tester);

    await tap(tester, 'forja-revert');
    expect(find.textContaining('cambios posteriores'), findsOneWidget);
    await tester.tap(find.text('Cancelar'));
    await settle(tester);
    expect(api.calls, isNot(contains('revert')));
    await tap(tester, 'forja-revert');
    await tap(tester, 'forja-confirm');
    expect(api.calls, contains('revert'));
    expect(find.byKey(const Key('forja-reverted')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(api.openStreams, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('stops an agent after confirming', (tester) async {
    api.replaceTask(forjaTask('t1', progress: 40));
    await open(tester);
    await tap(tester, 'forja-project-p1');
    expect(find.textContaining('Trabajando 40%'), findsOneWidget);
    await tap(tester, 'forja-task-t1');
    await tap(tester, 'forja-cancel');
    expect(api.calls, isNot(contains('cancel')));
    await tap(tester, 'forja-confirm');
    expect(find.text('Frenada'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('repeating a request after a network failure does not duplicate',
      (tester) async {
    await open(tester);
    await tap(tester, 'forja-project-p1');
    await tester.enterText(find.byKey(const Key('forja-goal')), 'Algo');
    await tester.pump();
    api.failure = const ForjaFailure(ForjaFailureKind.unreachable);
    await tap(tester, 'forja-send');
    expect(find.textContaining('no se duplica'), findsOneWidget);
    await tap(tester, 'forja-send');
    await tester.enterText(find.byKey(const Key('forja-goal')), 'Otra cosa');
    await tester.pump();
    await tap(tester, 'forja-send');
    expect(api.keys, hasLength(3));
    expect(api.keys[0], api.keys[1]);
    expect(api.keys[2], isNot(api.keys[0]));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('pauses in the background and follows again on return',
      (tester) async {
    await open(tester);
    expect(api.openStreams, 1);
    for (final state in [
      AppLifecycleState.inactive,
      AppLifecycleState.hidden,
      AppLifecycleState.paused
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(api.openStreams, 0);
    for (final state in [
      AppLifecycleState.hidden,
      AppLifecycleState.inactive,
      AppLifecycleState.resumed
    ]) {
      tester.binding.handleAppLifecycleStateChanged(state);
    }
    await settle(tester);
    expect(api.openStreams, 1);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('fits a narrow phone with large text', (tester) async {
    api.replaceTask(forjaTask('t1',
        status: ForjaTaskStatus.succeeded,
        hasChanges: true,
        goal: 'Un pedido largo ' * 20));
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.6;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);
    await tester.pumpWidget(MaterialApp(
        theme: agentDeckTheme(), home: ForjaPage(service: forjaService(api))));
    await settle(tester);
    await tap(tester, 'forja-project-p1');
    await tap(tester, 'forja-task-t1');
    expect(find.byKey(const Key('forja-review')), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(tester.takeException(), isNull);
  });

  testWidgets('is reached from Desarrollo, Home and Settings', (tester) async {
    iPhone(tester);
    final dir = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('agentdeck_forja_')))!;
    addTearDown(() => dir.delete(recursive: true));
    final secrets = _MemorySecrets();
    final services = (await tester.runAsync(() async {
      final services = await AgentDeckServices.bootstrap(
          directory: dir, secretBackend: secrets, forjaApi: (_, __) => api);
      await services.forja.save(forjaOrigin, 'forja_secreto');
      return services;
    }))!;
    // The token is in the Keychain backend and in no file.
    expect(secrets.values, hasLength(1));
    for (final file in dir.listSync().whereType<File>()) {
      expect(file.readAsStringSync(), isNot(contains('forja_secreto')));
    }

    await tester.pumpWidget(AgentDeckApp(services: services));
    await settle(tester);
    await tap(tester, 'dev-open-forja');
    expect(find.byType(ForjaPage), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    await tester.tap(find.widgetWithText(NavigationDestination, 'Home'));
    await settle(tester);
    await tap(tester, 'home-open-forja');
    expect(find.byType(ForjaPage), findsOneWidget);
    await tester.pageBack();
    await settle(tester);
    await tester.tap(find.widgetWithText(NavigationDestination, 'Settings'));
    await settle(tester);
    await tap(tester, 'settings-forja');
    expect(find.byKey(const Key('forja-address')), findsOneWidget);
  });
}
