import 'package:flutter/material.dart';

import '../features/agents/agents_page.dart';
import '../features/assistant/assistant_page.dart';
import '../features/assistant/assistant_sessions.dart';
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

  void _select(int index) => setState(() => selectedIndex = index);

  void _openAssistant() {
    Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => AssistantPage(
        connection: widget.services?.connection,
        sessions: _assistantSessions,
      ),
    ));
  }

  List<Widget> get pages => [
        HomePage(
          notifications: widget.services?.notifications,
          openServers: () => _select(1),
          openProjects: () => _select(2),
          openAgents: () => _select(3),
          openAssistant: _openAssistant,
        ),
        ServersPage(
          active: selectedIndex == 1,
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
          active: selectedIndex == 2,
        ),
        AgentsPage(
          coordinator: widget.services?.agents,
          serverProfiles: widget.services?.profiles,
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
              icon: Icon(Icons.smart_toy_outlined),
              selectedIcon: Icon(Icons.smart_toy),
              label: 'Agents'),
          NavigationDestination(
              icon: Icon(Icons.tune_outlined),
              selectedIcon: Icon(Icons.tune),
              label: 'Settings'),
        ],
      ),
    );
  }
}
