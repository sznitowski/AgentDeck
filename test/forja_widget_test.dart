import 'dart:io';

import 'package:agentdeck/app/agentdeck_app.dart';
import 'package:agentdeck/app/agentdeck_theme.dart';
import 'package:agentdeck/app/app_services.dart';
import 'package:agentdeck/core/domain/events.dart' as events;
import 'package:agentdeck/features/connections/infrastructure/platform_secure_credential_store.dart';
import 'package:agentdeck/features/forja/domain/forja_api.dart';
import 'package:agentdeck/features/forja/domain/forja_models.dart';
import 'package:agentdeck/features/forja/presentation/forja_page.dart';
import 'package:agentdeck/features/forja/presentation/forja_task_page.dart';
import 'package:agentdeck/features/forja/presentation/forja_widgets.dart';
import 'package:agentdeck/features/notifications/infrastructure/push_notification_service_impl.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

import 'support/fake_web_view.dart';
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
    expect(find.text('Pedile algo al agente'), findsOneWidget);
    api.replaceTask(forjaTask('t1'));
    api.push(const ForjaEvent(id: 1, type: 'task.updated', projectId: 'p1'));
    await settle(tester);
    expect(find.textContaining('Trabajando'), findsOneWidget);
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

  testWidgets('a token that stopped working is told apart from no connection',
      (tester) async {
    await open(tester);
    await tap(tester, 'forja-project-p1');
    // Revoked while the page is open: the live connection finds out.
    api.failure = const ForjaFailure(ForjaFailureKind.unauthorized);
    api.dropStreams();
    await tester.pump(const Duration(seconds: 2));
    await settle(tester);
    expect(find.text('El token no sirve'), findsOneWidget);
    expect(find.textContaining('Creá uno nuevo en la web'), findsOneWidget);
    expect(find.byKey(const Key('forja-offline')), findsNothing);
    api.failure = null;
    await tap(tester, 'forja-fix-settings');
    await tester.enterText(find.byKey(const Key('forja-token')), 'forja_nuevo');
    await tap(tester, 'forja-save');
    await tester.pageBack();
    await settle(tester);
    expect(find.byKey(const Key('forja-error')), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });

  group('the site', () {
    late FakeWebViewPlatform web;
    setUp(() => WebViewPlatform.instance = web = FakeWebViewPlatform());

    Future<void> openSite(WidgetTester tester) async {
      await open(tester);
      await tap(tester, 'forja-project-p1');
      await tap(tester, 'forja-open-site');
    }

    testWidgets('is turned on and shown, and links do not leave it',
        (tester) async {
      await openSite(tester);
      expect(api.calls, containsAllInOrder(['start:preview', 'view:preview']));
      expect(find.byKey(const Key('web-view')), findsOneWidget);
      final load = web.controller!.loaded.single;
      expect(load.uri.toString(), '$forjaOrigin:4444/__forja/view/un-solo-uso');
      // The token never reaches the web view.
      expect(load.headers, isEmpty);

      Future<bool> follows(String url, {bool main = true}) async =>
          await web.delegate!
              .onRequest(NavigationRequest(url: url, isMainFrame: main)) ==
          NavigationDecision.navigate;
      expect(await follows('$forjaOrigin:4444/contacto'), isTrue);
      expect(await follows('https://mapas.example/', main: false), isTrue);
      expect(await follows('https://otro.example/'), isFalse);
      expect(await follows('$forjaOrigin/proyectos'), isFalse);
      expect(await follows('mailto:hola@example.com'), isFalse);
      web.delegate!.onProgress(100);
      await settle(tester);
      expect(find.byType(LinearProgressIndicator), findsNothing);

      await tap(tester, 'forja-site-reload');
      expect(web.controller!.reloads, 1);
      await tap(tester, 'forja-site-menu');
      await tester.tap(find.text('Ver lo publicado'));
      await settle(tester);
      expect(find.text('Publicado'), findsOneWidget);
      expect(api.calls, containsAllInOrder(['start:live', 'view:live']));
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('says why it cannot be shown and recovers', (tester) async {
      api.site = const ForjaSite(
          state: 'failed', error: 'Falta el aislamiento en el servidor');
      await openSite(tester);
      expect(find.text('Falta el aislamiento en el servidor'), findsOneWidget);
      api.site = const ForjaSite(state: 'running');
      await tap(tester, 'forja-retry');
      expect(find.byKey(const Key('web-view')), findsOneWidget);

      // Replaced by another load: not a problem.
      web.delegate!.onError(const WebResourceError(
          errorCode: -999, description: '', isForMainFrame: true));
      await settle(tester);
      expect(find.byKey(const Key('web-view')), findsOneWidget);
      web.delegate!.onError(const WebResourceError(
          errorCode: -1009, description: '', isForMainFrame: true));
      await settle(tester);
      expect(find.text('Sin conexión con Forja'), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });

    testWidgets('can be turned off', (tester) async {
      await openSite(tester);
      await tap(tester, 'forja-site-menu');
      await tester.tap(find.text('Apagar la vista previa'));
      await settle(tester);
      expect(api.calls, contains('stop:preview'));
      expect(find.byKey(const Key('forja-goal')), findsOneWidget);
      await tester.pumpWidget(const SizedBox());
    });
  });

  testWidgets('tests the notices and says what is missing', (tester) async {
    api.noticeProblem = 'Falta activar el envío a Apple.';
    await open(tester);
    await tap(tester, 'forja-settings');
    await tap(tester, 'forja-test-notice');
    expect(find.text('Falta activar el envío a Apple.'), findsOneWidget);
    api.noticeProblem = null;
    await tap(tester, 'forja-test-notice');
    expect(find.textContaining('Enviado.'), findsOneWidget);
  });

  testWidgets('tapping a notice opens its task, also when it opens the app',
      (tester) async {
    iPhone(tester);
    // The address is read from a real file.
    Future<void> settleFiles() async {
      for (var i = 0; i < 15; i++) {
        await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 20)));
        await settle(tester);
      }
    }

    for (final id in ['t1', 't2']) {
      api.replaceTask(forjaTask(id,
          status: ForjaTaskStatus.failed, error: 'Falló la tarea $id'));
    }
    final dir = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('agentdeck_tap_')))!;
    addTearDown(() => dir.delete(recursive: true));
    final push = FakePushNotificationService()
      ..setPendingNotificationTap(const events.NotificationDestination(
          route: 'forja', projectId: 'p1', taskId: 't1'));
    final services = (await tester.runAsync(() async {
      final services = await AgentDeckServices.bootstrap(
          directory: dir,
          secretBackend: _MemorySecrets(),
          pushNotificationService: push,
          forjaApi: (_, __) => api);
      await services.forja.save(forjaOrigin, 'forja_x');
      return services;
    }))!;
    await tester.pumpWidget(AgentDeckApp(services: services));
    await settleFiles();
    expect(find.byType(ForjaPage), findsNothing);
    await tester.runAsync(services.startPushServices);
    await settleFiles();
    expect(find.text('Falló la tarea t1'), findsOneWidget);
    expect(push.getPendingNotificationTap(), isNull);
    // Going back leads to the projects.
    await tester.pageBack();
    await settleFiles();
    expect(find.text('Café Aurora'), findsOneWidget);

    push.emitNotificationTap(events.NotificationDestination.fromJson(
        const {'route': 'forja', 'projectId': 'p1', 'taskId': 't2'}));
    await settleFiles();
    expect(find.text('Falló la tarea t2'), findsOneWidget);
    push.emitNotificationTap(
        const events.NotificationDestination(route: 'project'));
    await settleFiles();
    expect(find.byType(ForjaTaskPage), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    expect(api.openStreams, 0);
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
    await tap(tester, 'forja-source-false');
    await tester.tap(find.text('Un repositorio de Git').last);
    await settle(tester);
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
    expect(find.text('Listo'), findsOneWidget);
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

  testWidgets('creates a project and starts its agent in one step',
      (tester) async {
    await open(tester);
    await tap(tester, 'forja-new-project');
    await tester.enterText(
        find.byKey(const Key('forja-project-name')), 'De una vez');
    final idea = find.text(ForjaIdeas.forNew[1]);
    await tester.ensureVisible(idea);
    await tester.pump();
    await tester.tap(idea);
    await settle(tester);
    expect(find.text('Crear y empezar'), findsOneWidget);
    await tap(tester, 'forja-create-project');
    await settle(tester);
    expect(api.calls, contains('createTask:claude-code'));
    expect(find.byType(ForjaTaskPage), findsOneWidget);
    expect(find.text('Trabajando'), findsOneWidget);
    // Back leads to the project, with nothing left to send twice.
    await tester.pageBack();
    await settle(tester);
    expect(find.text('De una vez'), findsOneWidget);
    expect(
        tester
            .widget<TextField>(find.byKey(const Key('forja-goal')))
            .controller!
            .text,
        isEmpty);
    expect(api.keys, hasLength(1));
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('asks again for what failed', (tester) async {
    api.replaceTask(forjaTask('t9',
        status: ForjaTaskStatus.failed, error: 'Se cortó', goal: 'Un mapa'));
    await open(tester);
    await tap(tester, 'forja-project-p1');
    expect(find.text('Ver qué pasó'), findsOneWidget);
    await tap(tester, 'forja-task-t9');
    api.failure = const ForjaFailure(ForjaFailureKind.unreachable);
    await tap(tester, 'forja-again');
    expect(find.byKey(const Key('forja-error')), findsWidgets);
    api.failure = null;
    await tap(tester, 'forja-again');
    // The same key: the first attempt may have arrived.
    expect(api.keys, hasLength(2));
    expect(api.keys.toSet(), hasLength(1));
    expect(find.text('Trabajando'), findsOneWidget);
    expect(find.text('Un mapa'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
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
    expect(find.text('Frenado'), findsOneWidget);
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
    await settle(tester);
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
    await tester.scrollUntilVisible(find.byKey(const Key('forja-task-t1')), 200,
        scrollable: find.byType(Scrollable).first);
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
