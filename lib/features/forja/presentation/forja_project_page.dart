import 'dart:math';

import 'package:flutter/material.dart';

import '../application/forja_live.dart';
import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_task_page.dart';
import 'forja_widgets.dart';

/// A project: ask its agent for something, and what was asked before.
class ForjaProjectPage extends StatefulWidget {
  const ForjaProjectPage(
      {super.key, required this.service, required this.project});

  final ForjaService service;
  final ForjaProject project;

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
  String? _error;
  String? _sendError;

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
      onConnected: (value) {
        if (mounted) setState(() => _connected = value);
      },
    );
    _load();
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
        _error = null;
      });
      if (!_covered) _live.start(cursor);
    } catch (error) {
      if (mounted) setState(() => _error = forjaFailure(error).message);
    } finally {
      _loading = false;
      if (mounted) {
        setState(() {});
        if (_again) _load();
      }
    }
  }

  /// The chosen agent, or the real one if there is one: the test agent does
  /// not do what it is asked.
  ForjaRunner? get _selected {
    ForjaRunner? find(bool Function(ForjaRunner) test) => _runners
        .where((runner) => runner.available && test(runner))
        .firstOrNull;
    return find((runner) => runner.id == _runner) ??
        find((runner) => runner.id != ForjaRunner.testId) ??
        find((runner) => true);
  }

  static String _newKey() {
    final random = Random.secure();
    return List.generate(
            16, (_) => random.nextInt(256).toRadixString(16).padLeft(2, '0'))
        .join();
  }

  Future<void> _send() async {
    final goal = _goal.text.trim();
    final inspiration = _inspiration.text.trim();
    final runner = _selected;
    if (goal.isEmpty || runner == null || _sending) return;
    final request = '${runner.id}\n$goal\n$inspiration';
    if (_attempt?.$1 != request) _attempt = (request, _newKey());
    FocusScope.of(context).unfocus();
    setState(() {
      _sending = true;
      _sendError = null;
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
        _sendError = failure.kind == ForjaFailureKind.unreachable
            ? '${failure.message} Podés repetirlo tranquilo: no se duplica.'
            : failure.message;
      });
    }
  }

  Future<void> _open(ForjaTask task) async {
    _covered = true;
    _live.stop();
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => ForjaTaskPage(service: widget.service, task: task)));
    _covered = false;
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tasks = _tasks;
    return Scaffold(
      appBar: AppBar(title: Text(widget.project.name)),
      body: SafeArea(
        child: RefreshIndicator(
          onRefresh: _load,
          child: ListView(
            physics: const AlwaysScrollableScrollPhysics(),
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 28),
            children: [
              if (_error != null)
                ForjaErrorCard(_error!, actions: [
                  TextButton(
                      onPressed: _loading ? null : _load,
                      child: const Text('Reintentar')),
                ])
              else if (!_connected)
                const ForjaOfflineNote(),
              _composer(theme),
              const SizedBox(height: 20),
              Text('Tareas', style: theme.textTheme.titleMedium),
              const SizedBox(height: 8),
              if (tasks == null && _error == null)
                const Center(
                    child: Padding(
                        padding: EdgeInsets.all(24),
                        child: CircularProgressIndicator())),
              if (tasks != null && tasks.isEmpty)
                const Text('Acá vas a ver el trabajo del agente.'),
              for (final task in tasks ?? <ForjaTask>[]) _taskTile(theme, task),
            ],
          ),
        ),
      ),
    );
  }

  Widget _composer(ThemeData theme) {
    final selected = _selected;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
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
            ExpansionTile(
              tilePadding: EdgeInsets.zero,
              shape: const Border(),
              title:
                  Text('Sumar inspiración', style: theme.textTheme.bodyMedium),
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
                      labelText: 'Estructura y estilo que te gustan',
                      helperText:
                          'Con tus palabras. El agente no copia textos, '
                          'imágenes ni marcas de otros sitios.',
                      helperMaxLines: 3,
                      counterText: ''),
                ),
                const SizedBox(height: 12),
              ],
            ),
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
            if (_sendError != null) ForjaErrorCard(_sendError!),
            ListenableBuilder(
              listenable: _goal,
              builder: (_, __) => FilledButton.icon(
                key: const Key('forja-send'),
                onPressed:
                    _sending || selected == null || _goal.text.trim().isEmpty
                        ? null
                        : _send,
                icon: const Icon(Icons.send, size: 18),
                label: Text(_sending ? 'Enviando…' : 'Darle la tarea'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _taskTile(ThemeData theme, ForjaTask task) {
    final (icon, label, color) = forjaStatus(theme.colorScheme, task.status);
    return Card(
      child: ListTile(
        key: Key('forja-task-${task.id}'),
        contentPadding: const EdgeInsets.fromLTRB(16, 4, 12, 4),
        leading: Icon(icon, color: color),
        title: Text(task.goal, maxLines: 2, overflow: TextOverflow.ellipsis),
        subtitle: Text([
          task.status == ForjaTaskStatus.running && task.progress > 0
              ? '$label ${task.progress}%'
              : label,
          forjaDate(task.createdAt),
          if (task.revertedAt != null) 'Se volvió a antes',
        ].join(' · ')),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _open(task),
      ),
    );
  }
}
