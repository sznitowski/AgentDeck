import 'package:flutter/material.dart';

import '../../app/agentdeck_theme.dart';
import '../../shared/page_frame.dart';
import '../notifications/application/notification_coordinator.dart';
import '../notifications/presentation/notification_center_page.dart';

class HomePage extends StatefulWidget {
  const HomePage({
    super.key,
    this.notifications,
    required this.openServers,
    required this.openProjects,
    required this.openDevelopment,
    required this.openAssistant,
    this.openForja,
  });

  final NotificationCoordinator? notifications;
  final VoidCallback openServers;
  final VoidCallback openProjects;
  final VoidCallback openDevelopment;
  final VoidCallback openAssistant;
  final VoidCallback? openForja;

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  int _unreadCount = 0;
  String _latestActivityText = 'Todavía no hay avisos';

  @override
  void initState() {
    super.initState();
    _refreshActivity();
  }

  Future<void> _refreshActivity() async {
    final notifications = widget.notifications;
    if (notifications == null) return;
    final unread = await notifications.getUnreadCount();
    final recent = await notifications.getRecentEvents(limit: 1);
    if (!mounted) return;
    setState(() {
      _unreadCount = unread;
      _latestActivityText =
          recent.isEmpty ? 'Todavía no hay avisos' : recent.first.title;
    });
  }

  Future<void> _openActivity() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => NotificationCenterPage(coordinator: widget.notifications),
    ));
    if (mounted) await _refreshActivity();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return PageFrame(
      title: 'AgentDeck',
      subtitle:
          'Conectate a tus servidores y seguí tus agentes desde el iPhone.',
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          DecoratedBox(
            decoration: BoxDecoration(
              color: AgentDeckColors.surfaceContainerHigh,
              borderRadius: BorderRadius.circular(22),
              border: Border.all(
                  color: AgentDeckColors.primary.withValues(alpha: 0.35)),
            ),
            child: Padding(
              padding: const EdgeInsets.all(20),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.hub_outlined,
                      color: AgentDeckColors.primary),
                  const SizedBox(height: 12),
                  Text('Tu espacio de trabajo',
                      style: theme.textTheme.titleLarge),
                  const SizedBox(height: 8),
                  const Text(
                    'Elegí un servidor para abrir una terminal, revisar un repositorio o conectarte a un agente.',
                  ),
                  const SizedBox(height: 16),
                  Wrap(
                    spacing: 8,
                    runSpacing: 8,
                    children: [
                      FilledButton(
                        onPressed: widget.openServers,
                        child: const Text('Servidores'),
                      ),
                      OutlinedButton(
                        onPressed: widget.openAssistant,
                        child: const Text('Asistente IA'),
                      ),
                      if (widget.openForja != null)
                        OutlinedButton(
                          key: const Key('home-open-forja'),
                          onPressed: widget.openForja,
                          child: const Text('Forja'),
                        ),
                    ],
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 26),
          Text('Avisos y actividad', style: theme.textTheme.titleLarge),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.notifications_outlined),
            title: Text(_latestActivityText),
            subtitle: Text(
              _unreadCount == 0 ? 'Ver historial' : '$_unreadCount sin leer',
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _openActivity,
          ),
          const Divider(),
          const SizedBox(height: 16),
          Text('Primeros pasos', style: theme.textTheme.titleLarge),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            leading: const Icon(Icons.dns_outlined),
            title: const Text('1. Conectá un servidor'),
            children: [
              const Text(
                'En Servers, tocá +. Cargá la IP o el dominio del servidor, '
                'el puerto SSH (normalmente 22) y tu usuario Linux. Elegí '
                'la autenticación que ya usás y verificá la huella al conectar.',
              ),
              TextButton(
                  onPressed: widget.openServers,
                  child: const Text('Ir a Servers')),
            ],
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            leading: const Icon(Icons.folder_outlined),
            title: const Text('2. Agregá un repositorio'),
            children: [
              const Text(
                'En Projects, tocá +, elegí el servidor y cargá la ruta '
                'absoluta del repositorio clonado en Linux. Ejemplo: '
                '/home/tuusuario/repos/mi-proyecto.',
              ),
              TextButton(
                  onPressed: widget.openProjects,
                  child: const Text('Ir a Projects')),
            ],
          ),
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            leading: const Icon(Icons.code),
            title: const Text('3. Trabajá con un agente'),
            children: [
              const Text(
                'Abrí el proyecto e iniciá un agente instalado en ese '
                'servidor, como Claude Code o Codex. En Desarrollo lo ves '
                'trabajar en vivo, respondés sus preguntas con botones y el '
                'copiloto te propone cómo seguir.',
              ),
              TextButton(
                  onPressed: widget.openDevelopment,
                  child: const Text('Ir a Desarrollo')),
            ],
          ),
        ],
      ),
    );
  }
}
