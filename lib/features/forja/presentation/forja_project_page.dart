import 'package:flutter/material.dart';

import '../application/forja_live.dart';
import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_settings_page.dart';
import 'forja_site_page.dart';
import 'forja_task_page.dart';
import 'forja_widgets.dart';

/// A project: ask its agent for something, and what was asked before.
class ForjaProjectPage extends StatefulWidget {
  const ForjaProjectPage(
      {super.key,
      required this.service,
      required this.project,
      this.request = ''});

  final ForjaService service;
  final ForjaProject project;

  /// What to ask the agent as soon as this opens, for a project just created.
  final String request;

  @override
  State<ForjaProjectPage> createState() => _ForjaProjectPageState();
}

class _ForjaProjectPageState extends State<ForjaProjectPage>
    with WidgetsBindingObserver {
  final _goal = TextEditingController();
  final _inspiration = TextEditingController();
  late final ForjaLive _live;
  List<ForjaTask>? _tasks;
  List<ForjaRunner> _runners = [];
  String? _runner;
  bool _loading = false;

  /// Something changed during a load: its answer may already be old.
  bool _again = false;
  bool _connected = true;
  bool _covered = false;
  bool _sending = false;
  ForjaFailure? _failure;
  ForjaFailure? _sendFailure;

  /// The request being sent and its key: repeating it after a network failure
  /// must not create the task twice.
  (String, String)? _attempt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _live = ForjaLive(
      connect: widget.service.api,
      projectId: widget.project.id,
      onEvent: _onEvent,
      onRefused: (failure) {
        if (mounted) setState(() => _failure = failure);
      },
      onConnected: (value) {
        if (mounted) setState(() => _connected = value);
      },
    );
    _goal.text = widget.request;
    _load().then((_) {
      // If the agents did not arrive, the request stays written.
      if (mounted && widget.request.isNotEmpty) _send();
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _live.stop();
    _goal.dispose();
    _inspiration.dispose();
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
    final progress = event.progress;
    if (progress != null) {
      setState(() => _tasks = [
            for (final task in _tasks ?? <ForjaTask>[])
              task.id == event.taskId ? task.withProgress(progress) : task,
          ]);
    } else if (event.type == 'task.updated' || event.type == 'task.reverted') {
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
      final (tasks, runners) =
          await (api.tasks(projectId: widget.project.id), api.runners()).wait;
      if (!mounted) return;
      setState(() {
        _tasks = tasks;
        _runners = runners;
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

  ForjaRunner? get _selected => pickForjaRunner(_runners, _runner);

  Future<void> _send() async {
    final goal = _goal.text.trim();
    final inspiration = _inspiration.text.trim();
    final runner = _selected;
    if (goal.isEmpty || runner == null || _sending) return;
    final request = '${runner.id}\n$goal\n$inspiration';
    if (_attempt?.$1 != request) _attempt = (request, newForjaRequestKey());
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _sendFailure = null;
    });
    try {
      final task = await (await widget.service.api()).createTask(
        projectId: widget.project.id,
        goal: goal,
        inspiration: inspiration,
        runner: runner.id,
        idempotencyKey: _attempt!.$2,
      );
      _attempt = null;
      _goal.clear();
      _inspiration.clear();
      if (!mounted) return;
      setState(() => _sending = false);
      await _open(task);
    } on ForjaFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _sending = false;
        _sendFailure = failure;
      });
    }
  }

  Future<void> _open(ForjaTask task) => _push(
      ForjaTaskPage(service: widget.service, taskId: task.id, task: task));

  void _settings() => _push(ForjaSettingsPage(service: widget.service));

  Future<void> _push(Widget page) async {
    _covered = true;
    _live.stop();
    await Navigator.of(context)
        .push<void>(MaterialPageRoute(builder: (_) => page));
    _covered = false;
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tasks = _tasks;
    // What runs now, even if newer tasks wait behind it.
    final current = tasks
            ?.where((task) => task.status == ForjaTaskStatus.running)
            .firstOrNull ??
        tasks?.firstOrNull;
    final others = [
      for (final task in tasks ?? <ForjaTask>[])
        if (task.id != current?.id) task
    ];
    return Scaffold(
      appBar: AppBar(title: Text(widget.project.name)),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
            children: [
              if (_failure case final failure?)
                ForjaFailureCard(failure,
                    onRetry: _loading ? null : _load, onSettings: _settings)
              else if (!_connected)
                const ForjaOfflineNote(),
              if (tasks == null && _failure == null)
                const Center(
                    child: Padding(
                        padding: EdgeInsets.all(24),
                        child: CircularProgressIndicator())),
              if (current != null) _currentTask(theme, current),
              const SizedBox(height: 8),
              // As wide as the cards around it.
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: OutlinedButton.icon(
                  key: const Key('forja-open-site'),
                  style: OutlinedButton.styleFrom(
                      minimumSize: const Size.fromHeight(48)),
                  onPressed: () => _push(ForjaSitePage(
                      service: widget.service, projectId: widget.project.id)),
                  icon: const Icon(Icons.phone_iphone_outlined),
                  label: const Text('Ver el sitio'),
                ),
              ),
              const SizedBox(height: 8),
              _composer(theme, first: current == null),
              if (others.isNotEmpty) ...[
                const SizedBox(height: 20),
                Text('Otras tareas', style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                for (final task in others) _taskTile(theme, task),
              ],
            ],
          ),
        ),
      ),
    );
  }

  Widget _currentTask(ThemeData theme, ForjaTask task) {
    final (background, foreground) =
        forjaStatusBlock(theme.colorScheme, task.status);
    return Card(
      color: background,
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: Key('forja-task-${task.id}'),
        onTap: () => _open(task),
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            ForjaStatusHeader(task),
            const SizedBox(height: 14),
            Text(task.goal,
                maxLines: 4,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodyLarge?.copyWith(color: foreground)),
            if (task.revertedAt != null)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text('Se volvió a antes',
                    style: TextStyle(
                        color: foreground, fontWeight: FontWeight.w600)),
              ),
            const SizedBox(height: 10),
            Row(children: [
              Expanded(
                child: Text(
                    switch (task.status) {
                      ForjaTaskStatus.running => 'Seguir en vivo',
                      ForjaTaskStatus.failed => 'Ver qué pasó',
                      ForjaTaskStatus.succeeded => 'Ver qué hizo',
                      _ => 'Ver la tarea',
                    },
                    style: TextStyle(
                        color: foreground, fontWeight: FontWeight.w600)),
              ),
              Icon(Icons.chevron_right, color: foreground),
            ]),
          ]),
        ),
      ),
    );
  }

  Widget _composer(ThemeData theme, {required bool first}) {
    final selected = _selected;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(first ? '¿Por dónde empezamos?' : 'Pedile otra cosa',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 12),
            TextField(
              key: const Key('forja-goal'),
              controller: _goal,
              enabled: !_sending,
              minLines: 3,
              maxLines: 10,
              maxLength: 8000,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                  labelText: 'Qué querés que haga',
                  alignLabelWithHint: true,
                  counterText: ''),
            ),
            ForjaIdeas(ForjaIdeas.forChange, controller: _goal),
            ExpansionTile(
              key: const Key('forja-more'),
              // Kept so that what was written there is still sent.
              maintainState: true,
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              title: Text('Más opciones', style: theme.textTheme.bodyMedium),
              children: [
                TextField(
                  key: const Key('forja-inspiration'),
                  controller: _inspiration,
                  enabled: !_sending,
                  minLines: 2,
                  maxLines: 6,
                  maxLength: 4000,
                  textCapitalization: TextCapitalization.sentences,
                  decoration: const InputDecoration(
                      labelText: 'Estilo que te gusta',
                      helperText:
                          'Con tus palabras. El agente no copia textos, '
                          'imágenes ni marcas de otros sitios.',
                      helperMaxLines: 3,
                      counterText: ''),
                ),
                const SizedBox(height: 12),
                if (_runners.isNotEmpty) ...[
                  DropdownButtonFormField<String>(
                    // The default is only known once the agents arrive.
                    key: Key('forja-runner-${selected?.id}'),
                    initialValue: selected?.id,
                    isExpanded: true,
                    decoration: const InputDecoration(labelText: 'Agente'),
                    items: [
                      for (final runner in _runners)
                        DropdownMenuItem(
                          value: runner.id,
                          enabled: runner.available,
                          child: Text(
                              runner.available
                                  ? runner.name
                                  : '${runner.name} (no disponible)',
                              overflow: TextOverflow.ellipsis),
                        ),
                    ],
                    onChanged: _sending
                        ? null
                        : (value) => setState(() => _runner = value),
                  ),
                  if (selected != null && selected.description.isNotEmpty)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: Text(selected.description,
                          style: theme.textTheme.bodySmall?.copyWith(
                              color: theme.colorScheme.onSurfaceVariant)),
                    ),
                  const SizedBox(height: 12),
                ],
              ],
            ),
            if (selected?.id == ForjaRunner.testId)
              const Padding(
                padding: EdgeInsets.only(bottom: 12),
                child: Text('Es el agente de prueba: escribe una página de '
                    'ejemplo, no lo que pedís.'),
              ),
            if (_sendFailure case final failure?)
              ForjaFailureCard(failure,
                  onSettings: _settings,
                  note: failure.kind == ForjaFailureKind.unreachable
                      ? 'Podés repetir el pedido tranquilo: no se duplica.'
                      : null),
            ListenableBuilder(
              listenable: _goal,
              builder: (_, __) => FilledButton.icon(
                key: const Key('forja-send'),
                style: forjaMainButton,
                onPressed:
                    _sending || selected == null || _goal.text.trim().isEmpty
                        ? null
                        : _send,
                icon: const Icon(Icons.send, size: 18),
                label: Text(_sending
                    ? 'Enviando…'
                    : (_tasks ?? []).any((task) => task.status.isActive)
                        ? 'Sumar a la cola'
                        : 'Pedir'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskTile(ThemeData theme, ForjaTask task) {
    final (_, label, color) = forjaStatus(theme.colorScheme, task.status);
    return Card(
      child: ListTile(
        key: Key('forja-task-${task.id}'),
        contentPadding: const EdgeInsets.fromLTRB(14, 6, 12, 6),
        leading: ForjaStatusBadge(task.status),
        title: Text(task.goal, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text.rich(TextSpan(children: [
          TextSpan(
              text: label,
              style: TextStyle(color: color, fontWeight: FontWeight.w600)),
          TextSpan(
              text: ' ${forjaAgo(task.createdAt)}'
                  '${task.revertedAt == null ? '' : ', se volvió a antes'}'),
        ])),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _open(task),
      ),
    );
  }
}
