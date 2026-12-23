import 'package:flutter/material.dart';

import '../shared/scroll_behavior.dart';
import 'agentdeck_theme.dart';
import 'app_services.dart';
import 'navigation_shell.dart';

class AgentDeckApp extends StatefulWidget {
  const AgentDeckApp({super.key, this.services});
  final AgentDeckServices? services;

  @override
  State<AgentDeckApp> createState() => _AgentDeckAppState();
}

class _AgentDeckAppState extends State<AgentDeckApp> {
  @override
  void dispose() {
    widget.services?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'AgentDeck',
      debugShowCheckedModeBanner: false,
      scrollBehavior: const AgentDeckScrollBehavior(),
      theme: agentDeckTheme(),
      home: NavigationShell(services: widget.services),
    );
  }
}
