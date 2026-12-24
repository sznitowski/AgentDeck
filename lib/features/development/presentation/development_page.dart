import 'dart:async';

import 'package:flutter/material.dart' hide ConnectionState;

import '../../../core/domain/agents.dart';
import '../../../core/domain/profiles.dart';
import '../../../shared/page_frame.dart';
import '../../connections/application/ssh_connection_service.dart';
import '../../connections/domain/ssh_models.dart';
import '../../copilot/application/copilot_service.dart';
import '../../copilot/domain/copilot_models.dart';
import '../../projects/domain/project_profile_repository.dart';
import '../../servers/domain/server_profile_repository.dart';
import '../../tmux/domain/tmux_models.dart';
import '../../transfer/application/transfer_service.dart';
import '../../transfer/presentation/transfer_pages.dart';
import '../application/development_service.dart';
import '../domain/development_models.dart';
import 'development_session_page.dart';

/// How often the session list is read while the tab is visible.
const devListInterval = Duration(seconds: 10);

/// The Desarrollo tab: the agents running on the connected server, from any
/// of the owner's devices, each opening a live view where the owner answers
/// with taps.
class DevelopmentPage extends StatefulWidget {
  const DevelopmentPage({
    super.key,
    this.connection,
    this.servers,
    this.projects,
    this.transfer,
    this.tmuxReferences,
    this.service,
    this.copilot,
    this.active = true,
    this.openServers,
    this.openProjects,
    this.openAgents,
    this.openForja,
  });

  final SshConnectionService? connection;
  final ServerProfileRepository? servers;
  final ProjectProfileRepository? projects;
  final TransferService? transfer;
  final TmuxSessionRepository? tmuxReferences;

  /// Defaults to one on [connection].
  final DevelopmentService? service;

  /// Defaults to one on [connection].
  final CopilotService? copilot;

  /// Whether this tab is the visible one.
  final bool active;
  final VoidCallback? openServers;
  final VoidCallback? openProjects;
  final VoidCallback? openAgents;
  final VoidCallback? openForja;

  @override
  State<DevelopmentPage> createState() => _DevelopmentPageState();
}

class _DevelopmentPageState extends State<DevelopmentPage> {
  List<ServerProfile> _servers = [];
  List<ProjectProfile> _projects = [];
  String? _selectedServerId;
  List<DevSessionInfo>? _sessions;
  bool _loadingSessions = false;
  bool _connecting = false;
  String? _error;
  StreamSubscription<ConnectionState>? _states;
  Timer? _timer;
  DevelopmentService? _ownService;
  CopilotService? _ownCopilot;

  DevelopmentService? get _service {
    final connection = widget.connection;
    if (widget.service != null) return widget.service;
    if (connection == null) return null;
    return _ownService ??= DevelopmentService(connection: connection);
  }

  CopilotService? get _copilot {
    final connection = widget.connection;
    if (widget.copilot != null) return widget.copilot;
    if (connection == null) return null;
    return _ownCopilot ??= CopilotService(connection: connection);
  }

  bool get _connected =>
      widget.connection?.state == ConnectionState.connected &&
      widget.connection?.connectedProfileId != null;

  ServerProfile? get _server {
    final connectedId = widget.connection?.connectedProfileId;
    final id = _connected ? connectedId : _selectedServerId;
    for (final server in _servers) {
      if (server.id == id) return server;
    }
    return _servers.isEmpty ? null : _servers.first;
  }

  @override
  void initState() {
    super.initState();
    _states = widget.connection?.states.listen(_onConnection);
    if (widget.active) _activate();
  }

  @override
  void didUpdateWidget(DevelopmentPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !oldWidget.active) _activate();
    if (!widget.active && oldWidget.active) _stopTimer();
  }

  @override
  void dispose() {
    _states?.cancel();
    _stopTimer();
    super.dispose();
  }

  void _activate() {
    unawaited(_loadProfiles());
    _startTimer();
  }

  void _startTimer() {
    _timer ??= Timer.periodic(devListInterval, (_) {
      if (_connected) unawaited(_loadSessions(quiet: true));
    });
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  void _onConnection(ConnectionState state) {
    if (!mounted) return;
    setState(() {
      if (state != ConnectionState.connected) _sessions = null;
    });
    if (state == ConnectionState.connected && widget.active) {
      unawaited(_loadSessions());
    }
  }

  Future<void> _loadProfiles() async {
    final servers = widget.servers;
    final projects = widget.projects;
    if (servers == null) return;
    try {
      final serverList = await servers.all();
      final projectList =
          projects == null ? <ProjectProfile>[] : await projects.all();
      if (!mounted) return;
      setState(() {
        _servers = serverList;
        _projects = projectList;
        if (_selectedServerId == null ||
            !serverList.any((server) => server.id == _selectedServerId)) {
          _selectedServerId = serverList.isEmpty ? null : serverList.first.id;
        }
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = 'No pude leer los servidores guardados.');
      }
    }
    if (_connected) await _loadSessions();
  }

  Future<void> _loadSessions({bool quiet = false}) async {
    final service = _service;
    final serverId = widget.connection?.connectedProfileId;
    if (service == null || serverId == null || _loadingSessions) return;
    _loadingSessions = true;
    if (!quiet && mounted) setState(() => _error = null);
    try {
      final sessions = await service.listSessions(serverId);
      if (!mounted) return;
      setState(() {
        _sessions = sessions;
        _error = null;
      });
    } on DevFailure catch (failure) {
      if (mounted) setState(() => _error = devFailureMessage(failure.kind));
    } catch (_) {
      if (mounted) {
        setState(() => _error = devFailureMessage(DevFailureKind.badReply));
      }
    } finally {
      _loadingSessions = false;
      if (mounted) setState(() {});
    }
  }

  Future<void> _connect() async {
    final server = _server;
    final connection = widget.connection;
    if (server == null || connection == null || _connecting) return;
    setState(() {
      _connecting = true;
      _error = null;
    });
    try {
      await connection.connect(server);
    } on SshFailure catch (failure) {
      if (mounted) setState(() => _error = _connectMessage(failure));
    } catch (_) {
      if (mounted) setState(() => _error = 'No pude conectar al servidor.');
    } finally {
      if (mounted) setState(() => _connecting = false);
    }
  }

  String _connectMessage(SshFailure failure) => switch (failure.kind) {
        SshFailureKind.hostUnknown =>
          'Es la primera conexión a este servidor desde este dispositivo. '
              'Conectate una vez desde Servers para verificar su huella.',
        SshFailureKind.hostMismatch ||
        SshFailureKind.hostRevoked =>
          'La huella del servidor no coincide con la guardada. Revisalo en '
              'Servers antes de conectar.',
        SshFailureKind.authentication =>
          'El servidor rechazó el usuario o la clave.',
        SshFailureKind.missingCredential =>
          'Falta la clave de este servidor en el dispositivo. Recibí la '
              'configuración de nuevo o editá el servidor.',
        SshFailureKind.timeout ||
        SshFailureKind.network ||
        SshFailureKind.dns ||
        SshFailureKind.refused =>
          'No pude llegar al servidor. Revisá la conexión a internet.',
        SshFailureKind.invalidProfile =>
          'Ya hay una conexión abierta o en curso.',
        _ => 'No pude conectar al servidor (${failure.kind.name}).',
      };

  Future<void> _receive() async {
    final transfer = widget.transfer;
    if (transfer == null) return;
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => ReceiveConfigurationPage(service: transfer),
    ));
    if (mounted) await _loadProfiles();
  }

  ProjectProfile? _projectFor(DevSessionInfo session, String serverId) {
    String clean(String path) => path.length > 1 && path.endsWith('/')
        ? path.substring(0, path.length - 1)
        : path;
    final folder = clean(session.path);
    for (final project in _projects) {
      if (project.serverId == serverId &&
          clean(project.workingDirectory) == folder) {
        return project;
      }
    }
    return null;
  }

  String _folderLabel(String path) {
    final parts = path.split('/').where((part) => part.isNotEmpty);
    return parts.isEmpty ? path : parts.last;
  }

  Future<void> _open(ServerProfile server, DevSessionInfo session) async {
    final service = _service;
    final copilot = _copilot;
    if (service == null || copilot == null) return;
    final project = _projectFor(session, server.id);
    final target = CopilotTarget(
      serverId: server.id,
      sessionName: session.name,
      workingDirectory: session.path,
      agentName: providerLabel(session.providerId),
      providerId: session.providerId,
    );
    _stopTimer();
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => DevelopmentSessionPage(
        server: server,
        target: target,
        title: project?.name ?? _folderLabel(session.path),
        projectId: project?.id,
        service: service,
        copilot: copilot,
        tmuxReferences: widget.tmuxReferences,
      ),
    ));
    if (!mounted) return;
    if (widget.active) _startTimer();
    if (_connected) unawaited(_loadSessions(quiet: true));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return RefreshIndicator(
      onRefresh: _loadProfiles,
      child: PageFrame(
        title: 'Desarrollo',
        subtitle: 'Seguí a tus agentes en vivo y respondeles con un toque.',
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              if (widget.openAgents != null)
                OutlinedButton.icon(
                  key: const Key('dev-open-agents'),
                  onPressed: widget.openAgents,
                  icon: const Icon(Icons.smart_toy_outlined, size: 18),
                  label: const Text('Agents'),
                ),
              if (_connected)
                OutlinedButton.icon(
                  key: const Key('dev-refresh'),
                  onPressed: _loadingSessions ? null : _loadSessions,
                  icon: const Icon(Icons.refresh, size: 18),
                  label: const Text('Actualizar'),
                ),
            ]),
            const SizedBox(height: 16),
            if (widget.openForja != null)
              Card(
                child: ListTile(
                  key: const Key('dev-open-forja'),
                  leading: Icon(Icons.local_fire_department_outlined,
                      color: theme.colorScheme.primary),
                  title: const Text('Forja'),
                  subtitle: const Text('Tus proyectos web y sus agentes'),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: widget.openForja,
                ),
              ),
            ..._body(theme),
          ],
        ),
      ),
    );
  }

  List<Widget> _body(ThemeData theme) {
    if (widget.connection == null || widget.servers == null) {
      return [
        const Text('Desarrollo necesita los servicios de la app.'),
      ];
    }
    final server = _server;
    if (server == null) return [_welcome(theme)];
    return [
      _serverCard(theme, server),
      if (_error != null)
        Padding(
          padding: const EdgeInsets.only(top: 12),
          child: Text(_error!,
              key: const Key('dev-list-error'),
              style: TextStyle(color: theme.colorScheme.error)),
        ),
      const SizedBox(height: 16),
      if (_connected) ..._sessionList(theme, server),
    ];
  }

  Widget _welcome(ThemeData theme) => Card(
        key: const Key('dev-welcome'),
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.devices_outlined, color: theme.colorScheme.primary),
              const SizedBox(height: 10),
              Text('Traé tu configuración', style: theme.textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text('En la app de la computadora, abrí Settings › Pasar '
                  'configuración a otro dispositivo. Después tocá Recibir '
                  'configuración acá y cargá el código: llegan tus servidores, '
                  'sus claves, las huellas verificadas y tus proyectos.'),
              const SizedBox(height: 14),
              Wrap(spacing: 8, runSpacing: 8, children: [
                if (widget.transfer != null)
                  FilledButton.icon(
                    key: const Key('dev-receive'),
                    onPressed: _receive,
                    icon: const Icon(Icons.download_outlined),
                    label: const Text('Recibir configuración'),
                  ),
                if (widget.openServers != null)
                  OutlinedButton(
                    onPressed: widget.openServers,
                    child: const Text('Agregar un servidor a mano'),
                  ),
              ]),
            ],
          ),
        ),
      );

  Widget _serverCard(ThemeData theme, ServerProfile server) {
    final scheme = theme.colorScheme;
    final connected = _connected;
    final state = widget.connection?.state;
    final busy = _connecting ||
        state == ConnectionState.connecting ||
        state == ConnectionState.reconnecting;
    return Card(
      key: const Key('dev-server'),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 12, 12),
        child: Row(children: [
          Icon(connected ? Icons.cloud_done_outlined : Icons.cloud_off_outlined,
              color: connected ? scheme.tertiary : scheme.onSurfaceVariant),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (!connected && _servers.length > 1)
                  DropdownButton<String>(
                    key: const Key('dev-server-picker'),
                    value: server.id,
                    isExpanded: true,
                    underline: const SizedBox.shrink(),
                    items: [
                      for (final item in _servers)
                        DropdownMenuItem(
                            value: item.id, child: Text(item.name)),
                    ],
                    onChanged: busy
                        ? null
                        : (id) => setState(() => _selectedServerId = id),
                  )
                else
                  Text(server.name, style: theme.textTheme.titleMedium),
                Text(
                    connected
                        ? 'Conectado'
                        : busy
                            ? 'Conectando…'
                            : 'Sin conexión',
                    style: theme.textTheme.bodySmall
                        ?.copyWith(color: scheme.onSurfaceVariant)),
              ],
            ),
          ),
          if (!connected)
            FilledButton(
              key: const Key('dev-connect'),
              onPressed: busy ? null : _connect,
              child: busy
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Text('Conectar'),
            ),
        ]),
      ),
    );
  }

  List<Widget> _sessionList(ThemeData theme, ServerProfile server) {
    final sessions = _sessions;
    if (sessions == null) {
      return [
        const Center(
            child: Padding(
                padding: EdgeInsets.all(24),
                child: CircularProgressIndicator())),
      ];
    }
    if (sessions.isEmpty) {
      return [
        Card(
          key: const Key('dev-empty'),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('No hay agentes corriendo en ${server.name}',
                    style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                const Text('Abrí un proyecto en Projects e iniciá Claude Code '
                    'u otro agente. Aparece acá aunque lo inicies desde la '
                    'computadora.'),
                if (widget.openProjects != null) ...[
                  const SizedBox(height: 12),
                  FilledButton.tonal(
                    onPressed: widget.openProjects,
                    child: const Text('Ir a Projects'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ];
    }
    return [
      Text('Agentes en ${server.name}', style: theme.textTheme.titleMedium),
      const SizedBox(height: 8),
      for (final session in sessions) _sessionTile(theme, server, session),
    ];
  }

  Widget _sessionTile(
      ThemeData theme, ServerProfile server, DevSessionInfo session) {
    final scheme = theme.colorScheme;
    final project = _projectFor(session, server.id);
    final (icon, label, color) = switch (session.claudeStatus) {
      'busy' => (Icons.autorenew, 'Trabajando', scheme.primary),
      'idle' => (Icons.pause_circle_outline, 'En espera', scheme.secondary),
      _ => (Icons.smart_toy_outlined, 'Activo', scheme.onSurfaceVariant),
    };
    return Card(
      key: Key('dev-session-${session.name}'),
      child: ListTile(
        contentPadding: const EdgeInsets.fromLTRB(16, 6, 12, 6),
        leading: Icon(icon, color: color),
        title: Text(project?.name ?? _folderLabel(session.path)),
        subtitle: Text(
            '${providerLabel(session.providerId)} · $label\n${session.path}',
            maxLines: 2,
            overflow: TextOverflow.ellipsis),
        isThreeLine: true,
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _open(server, session),
      ),
    );
  }
}
