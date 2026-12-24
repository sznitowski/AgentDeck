import 'dart:async';

import 'package:flutter/material.dart';

import '../core/domain/events.dart' as events;
import '../features/agents/agents_page.dart';
import '../features/assistant/assistant_page.dart';
import '../features/assistant/assistant_sessions.dart';
import '../features/development/presentation/development_page.dart';
import '../features/forja/presentation/forja_page.dart';
import '../features/home/home_page.dart';
import '../features/projects/projects_page.dart';
import '../features/servers/servers_page.dart';
import '../features/settings/settings_page.dart';
import 'app_services.dart';

class NavigationShell extends StatefulWidget {
  const NavigationShell({super.key, this.services});
  final AgentDeckServices? services;

  @override
  State<NavigationShell> createState() => _NavigationShellState();
}

class _NavigationShellState extends State<NavigationShell> {
  int selectedIndex = 0;

  /// Assistant conversations per server profile, in memory for the app's life.
  final _assistantSessions = AssistantSessions();

  StreamSubscription<events.NotificationDestination>? _taps;

  @override
  void initState() {
    super.initState();
    final services = widget.services;
    if (services == null) return;
    _taps = services.pushService.onNotificationTap.listen(_openTap);
    unawaited(_openLaunchTap(services));
  }

  @override
  void dispose() {
    unawaited(_taps?.cancel());
    super.dispose();
  }

  /// The notice that opened the app, if one did.
  Future<void> _openLaunchTap(AgentDeckServices services) async {
    await services.pushReady;
    final tap = services.pushService.getPendingNotificationTap();
    // Others keep opening the app where it was.
    if (!mounted || tap?.route != 'forja') return;
    services.pushService.clearPendingNotificationTap();
    _openTap(tap!);
  }

  void _openTap(events.NotificationDestination tap) {
    final forja = widget.services?.forja;
    if (!mounted || forja == null || tap.route != 'forja') return;
    Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => ForjaPage(service: forja, openTaskId: tap.taskId)));
  }

  void _select(int index) => setState(() => selectedIndex = index);

  /// The agents this device launched and the providers on the connected
  /// server; reached from Desarrollo. The page brings its own app bar.
  void _openAgents() {
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => AgentsPage(
        coordinator: widget.services?.agents,
        serverProfiles: widget.services?.profiles,
      ),
    ));
  }

  /// The owner's web projects; reached from Desarrollo and Home.
  VoidCallback? get _openForja {
    final forja = widget.services?.forja;
    if (forja == null) return null;
    return () => Navigator.of(context).push<void>(
        MaterialPageRoute(builder: (_) => ForjaPage(service: forja)));
  }

  void _openAssistant() {
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => AssistantPage(
        connection: widget.services?.connection,
        sessions: _assistantSessions,
      ),
    ));
  }

  List<Widget> get pages => [
        DevelopmentPage(
          active: selectedIndex == 0,
          connection: widget.services?.connection,
          servers: widget.services?.profiles,
          projects: widget.services?.projects,
          transfer: widget.services?.transfer,
          tmuxReferences: widget.services?.tmuxReferences,
          openServers: () => _select(2),
          openProjects: () => _select(3),
          openAgents: widget.services == null ? null : _openAgents,
          openForja: _openForja,
        ),
        HomePage(
          notifications: widget.services?.notifications,
          openServers: () => _select(2),
          openProjects: () => _select(3),
          openDevelopment: () => _select(0),
          openAssistant: _openAssistant,
          openForja: _openForja,
        ),
        ServersPage(
          active: selectedIndex == 2,
          profiles: widget.services?.profiles,
          credentials: widget.services?.credentials,
          knownHosts: widget.services?.knownHosts,
          connection: widget.services?.connection,
          tmuxReferences: widget.services?.tmuxReferences,
        ),
        ProjectsPage(
          projects: widget.services?.projects,
          servers: widget.services?.profiles,
          connection: widget.services?.connection,
          agents: widget.services?.agents,
          notifications: widget.services?.notifications,
          active: selectedIndex == 3,
        ),
        SettingsPage(
          pushService: widget.services?.pushService,
          pushRelayClient: widget.services?.pushRelayClient,
          pushRelayPairing: widget.services?.pushRelayPairing,
          installationIdentity: widget.services?.installationIdentity,
          pushRegistrations: widget.services?.pushRegistrations,
          relayConfig: widget.services?.relayConfig,
          pushRegistration: widget.services?.pushRegistration,
          panelSync: widget.services?.panelSync,
          transfer: widget.services?.transfer,
          forja: widget.services?.forja,
        ),
      ];

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body:
          SafeArea(child: IndexedStack(index: selectedIndex, children: pages)),
      bottomNavigationBar: NavigationBar(
        selectedIndex: selectedIndex,
        onDestinationSelected: _select,
        destinations: const [
          NavigationDestination(
              icon: Icon(Icons.auto_awesome_outlined),
              selectedIcon: Icon(Icons.auto_awesome),
              label: 'Desarrollo'),
          NavigationDestination(
              icon: Icon(Icons.space_dashboard_outlined),
              selectedIcon: Icon(Icons.space_dashboard),
              label: 'Home'),
          NavigationDestination(
              icon: Icon(Icons.dns_outlined),
              selectedIcon: Icon(Icons.dns),
              label: 'Servers'),
          NavigationDestination(
              icon: Icon(Icons.folder_outlined),
              selectedIcon: Icon(Icons.folder),
              label: 'Projects'),
          NavigationDestination(
              icon: Icon(Icons.tune_outlined),
              selectedIcon: Icon(Icons.tune),
              label: 'Settings'),
        ],
      ),
    );
  }
}
