import 'dart:async';

import 'package:flutter/material.dart';

import '../application/forja_live.dart';
import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_new_project_page.dart';
import 'forja_project_page.dart';
import 'forja_settings_page.dart';
import 'forja_task_page.dart';
import 'forja_widgets.dart';

/// Forja: the owner's web projects, and which ones have an agent at work.
class ForjaPage extends StatefulWidget {
  const ForjaPage({super.key, required this.service, this.openTaskId});

  final ForjaService service;

  /// Task to show on top, when a notice about it was tapped.
  final String? openTaskId;

  @override
  State<ForjaPage> createState() => _ForjaPageState();
}

class _ForjaPageState extends State<ForjaPage> with WidgetsBindingObserver {
  late final ForjaLive _live;
  List<ForjaProject>? _projects;

  /// The task that matters in each project: what runs, or else the newest.
  Map<String, ForjaTask> _last = {};
  ForjaFailure? _failure;
  bool _loading = false;

  /// Something changed during a load: its answer may already be old.
  bool _again = false;
  bool _connected = true;

  /// Another page is on top, or the app is in the background.
  bool _covered = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _live = ForjaLive(
      connect: widget.service.api,
      onEvent: _onEvent,
      onRefused: (failure) {
        if (mounted) setState(() => _failure = failure);
      },
      onConnected: (value) {
        if (mounted) setState(() => _connected = value);
      },
    );
    final taskId = widget.openTaskId;
    if (taskId == null) {
      _load();
    } else {
      _covered = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          _push(ForjaTaskPage(service: widget.service, taskId: taskId));
        }
      });
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _live.stop();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (_covered) return;
    if (state == AppLifecycleState.resumed) {
      _load();
    } else if (state == AppLifecycleState.paused) {
      _live.stop();
    }
  }

  void _onEvent(ForjaEvent event) {
    if (event.type == 'task.updated' || event.type.startsWith('project.')) {
      _load();
    }
  }

  Future<void> _load() async {
    if (_loading) {
      _again = true;
      return;
    }
    _again = false;
    setState(() => _loading = true);
    try {
      final api = await widget.service.api();
      final cursor = await api.lastEventId();
      final (projects, tasks) = await (api.projects(), api.tasks()).wait;
      if (!mounted) return;
      setState(() {
        _last = {
          for (final task in tasks.reversed) task.projectId: task,
          for (final task in tasks)
            if (task.status == ForjaTaskStatus.running) task.projectId: task,
        };
        bool active(ForjaProject project) =>
            _last[project.id]?.status.isActive ?? false;
        _projects = [
          ...projects.where(active),
          ...projects.where((project) => !active(project)),
        ];
        _failure = null;
      });
      if (!_covered) _live.start(cursor);
    } catch (error) {
      if (mounted) setState(() => _failure = forjaFailure(error));
    } finally {
      _loading = false;
      if (mounted) {
        setState(() {});
        if (_again) _load();
      }
    }
  }

  Future<void> _push(Widget page) async {
    _covered = true;
    _live.stop();
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => page));
    _covered = false;
    if (mounted) await _load();
  }

  void _settings() => _push(ForjaSettingsPage(service: widget.service));

  @override
  Widget build(BuildContext context) {
    final failure = _failure;
    final projects = _projects;
    final missing = failure?.kind == ForjaFailureKind.notConfigured;
    return Scaffold(
      appBar: AppBar(title: const Text('Forja'), actions: [
        IconButton(
          key: const Key('forja-settings'),
          tooltip: 'Dirección y token',
          onPressed: _settings,
          icon: const Icon(Icons.tune_outlined),
        ),
      ]),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
            children: [
              if (missing)
                _welcome()
              else ...[
                if (failure != null)
                  ForjaFailureCard(failure,
                      onRetry: _loading ? null : _load, onSettings: _settings)
                else if (!_connected)
                  const ForjaOfflineNote(),
                if (projects == null && failure == null)
                  const Center(
                      child: Padding(
                          padding: EdgeInsets.all(32),
                          child: CircularProgressIndicator())),
                if (projects != null) ..._list(projects),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _welcome() {
    final theme = Theme.of(context);
    return Card(
      key: const Key('forja-welcome'),
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.local_fire_department_outlined,
              color: theme.colorScheme.primary),
          const SizedBox(height: 10),
          Text('Conectá tu Forja', style: theme.textTheme.titleLarge),
          const SizedBox(height: 8),
          const Text(
              'Cargá la dirección de tu servidor y un token. Después vas '
              'a poder crear proyectos, darles tareas a los agentes y revisar '
              'lo que hicieron.'),
          const SizedBox(height: 14),
          FilledButton(
            key: const Key('forja-configure'),
            style: forjaMainButton,
            onPressed: _settings,
            child: const Text('Configurar'),
          ),
        ]),
      ),
    );
  }

  List<Widget> _list(List<ForjaProject> projects) {
    final theme = Theme.of(context);
    return [
      if (projects.isEmpty)
        Padding(
          key: const Key('forja-empty'),
          padding: const EdgeInsets.fromLTRB(4, 24, 4, 20),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Icon(Icons.local_fire_department_outlined,
                size: 44, color: theme.colorScheme.primary),
            const SizedBox(height: 12),
            Text('Hagamos tu primer sitio',
                style: theme.textTheme.headlineSmall),
            const SizedBox(height: 8),
            const Text('Ponele un nombre y contá qué querés. El agente lo arma '
                'y vos lo ves crecer.'),
          ]),
        ),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4),
        child: FilledButton.icon(
          key: const Key('forja-new-project'),
          style: forjaMainButton,
          onPressed: () => _push(
              ForjaNewProjectPage(service: widget.service, projects: projects)),
          icon: const Icon(Icons.add),
          label: const Text('Nuevo proyecto'),
        ),
      ),
      const SizedBox(height: 12),
      for (final project in projects) _projectTile(theme, project),
    ];
  }

  Widget _projectTile(ThemeData theme, ForjaProject project) {
    final task = _last[project.id];
    return Card(
      child: ListTile(
        key: Key('forja-project-${project.id}'),
        contentPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
        leading: ForjaStatusBadge(task?.status),
        title: Text(project.name, style: theme.textTheme.titleMedium),
        subtitle: task == null
            ? const Text('Pedile algo al agente')
            : Text.rich(TextSpan(children: [
                TextSpan(
                    text: forjaStatus(theme.colorScheme, task.status).$2,
                    style: TextStyle(
                        color: forjaStatus(theme.colorScheme, task.status).$3,
                        fontWeight: FontWeight.w600)),
                TextSpan(text: ' ${forjaAgo(task.createdAt)}'),
              ])),
        trailing: const Icon(Icons.chevron_right),
        onTap: () =>
            _push(ForjaProjectPage(service: widget.service, project: project)),
      ),
    );
  }
}
