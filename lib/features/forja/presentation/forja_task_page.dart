import 'package:flutter/material.dart';

import '../application/forja_service.dart';
import '../application/forja_task_controller.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_diff_page.dart';
import 'forja_settings_page.dart';
import 'forja_site_page.dart';
import 'forja_widgets.dart';

/// A task, live: what the agent is doing, stop it, review it, go back.
class ForjaTaskPage extends StatefulWidget {
  const ForjaTaskPage(
      {super.key, required this.service, required this.taskId, this.task});

  final ForjaService service;
  final String taskId;

  /// What is already known of it. Coming from a notice, nothing.
  final ForjaTask? task;

  @override
  State<ForjaTaskPage> createState() => _ForjaTaskPageState();
}

class _ForjaTaskPageState extends State<ForjaTaskPage>
    with WidgetsBindingObserver {
  late final ForjaTaskController _controller;
  final _repeatKey = newForjaRequestKey();
  bool _repeating = false;
  ForjaFailure? _repeatFailure;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _controller = ForjaTaskController(
        connect: widget.service.api, taskId: widget.taskId, task: widget.task)
      ..load();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) _controller.setVisible(true);
    if (state == AppLifecycleState.paused) _controller.setVisible(false);
  }

  Future<bool> _confirm(String title, String body, String action) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title),
          content: Text(body),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: const Text('Cancelar')),
            FilledButton(
                key: const Key('forja-confirm'),
                onPressed: () => Navigator.pop(context, true),
                child: Text(action)),
          ],
        ),
      ) ??
      false;

  Future<void> _cancel() async {
    if (await _confirm(
        '¿Frenar al agente?',
        'Lo que ya cambió queda en el proyecto: después podés revisarlo o '
            'volver a antes.',
        'Frenar')) {
      await _controller.cancel();
    }
  }

  Future<void> _revert() async {
    if (!await _confirm(
        '¿Volver a como estaba antes de esta tarea?',
        'También se deshacen los cambios posteriores a la tarea. Todo queda '
            'guardado en el historial del proyecto.',
        'Volver a antes')) {
      return;
    }
    if (await _controller.revert() && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
          content: Text('El proyecto volvió a como estaba antes.')));
    }
  }

  Future<void> _push(Widget page) =>
      Navigator.of(context).push<void>(MaterialPageRoute(builder: (_) => page));

  void _seeSite(ForjaTask task) =>
      _push(ForjaSitePage(service: widget.service, projectId: task.projectId));

  /// Asks for the same thing again and follows the new task.
  Future<void> _again(ForjaTask task) async {
    setState(() {
      _repeating = true;
      _repeatFailure = null;
    });
    try {
      final repeated = await (await widget.service.api()).createTask(
        projectId: task.projectId,
        goal: task.goal,
        inspiration: task.inspiration,
        runner: task.runner,
        idempotencyKey: _repeatKey,
      );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement<void, void>(MaterialPageRoute(
          builder: (_) => ForjaTaskPage(
              service: widget.service, taskId: repeated.id, task: repeated)));
    } on ForjaFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _repeating = false;
        _repeatFailure = failure;
      });
    }
  }

  void _review() =>
      _push(ForjaDiffPage(service: widget.service, taskId: widget.taskId));

  Future<void> _settings() async {
    await _push(ForjaSettingsPage(service: widget.service));
    if (mounted) await _controller.load();
  }

  /// Before the task is known.
  Widget _opening() => Scaffold(
        appBar: AppBar(title: const Text('Tarea')),
        body: SafeArea(
          child: Padding(
            padding: const EdgeInsets.all(20),
            child: switch (_controller.failure) {
              final failure? => ForjaFailureCard(failure,
                  onRetry: _controller.loading ? null : _controller.load,
                  onSettings: _settings),
              null => const Center(child: CircularProgressIndicator()),
            },
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ListenableBuilder(
      listenable: _controller,
      builder: (context, _) {
        final task = _controller.task;
        if (task == null) return _opening();
        return Scaffold(
          appBar: AppBar(
            title: const Text('Tarea'),
            actions: [
              IconButton(
                key: const Key('forja-task-site'),
                tooltip: 'Ver el sitio',
                onPressed: () => _seeSite(task),
                icon: const Icon(Icons.phone_iphone_outlined),
              ),
              IconButton(
                tooltip: 'Actualizar',
                onPressed: _controller.loading ? null : _controller.load,
                icon: const Icon(Icons.refresh),
              ),
            ],
          ),
          body: SafeArea(
            child: Column(children: [
              Container(
                margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                    color: forjaStatusBlock(theme.colorScheme, task.status).$1,
                    borderRadius: BorderRadius.circular(16)),
                child: ForjaStatusHeader(task,
                    labelKey: const Key('forja-task-status')),
              ),
              Expanded(child: _log(theme, task)),
              _actions(theme, task),
            ]),
          ),
        );
      },
    );
  }

  Widget _log(ThemeData theme, ForjaTask task) {
    final scheme = theme.colorScheme;
    final lines = _controller.lines;
    final ending = <Widget>[
      if (task.summary?.isNotEmpty ?? false)
        _bubble(theme, scheme.surfaceContainerHigh, Alignment.centerLeft,
            'Resumen del agente', task.summary!),
      if (task.error?.isNotEmpty ?? false) ForjaErrorCard(task.error!),
      if (task.status == ForjaTaskStatus.succeeded && !task.hasChanges)
        const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text('No cambió ningún archivo.')),
      if (task.revertedAt != null)
        Padding(
          key: const Key('forja-reverted'),
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Text('El proyecto volvió a como estaba antes de esta tarea el '
              '${forjaDate(task.revertedAt!)}.'),
        ),
    ];
    final count = 1 + lines.length + ending.length;
    // Reversed, so it opens at the end and follows new lines.
    return Align(
      alignment: Alignment.topCenter,
      child: ListView.builder(
        key: const Key('forja-log'),
        reverse: true,
        shrinkWrap: true,
        padding: const EdgeInsets.all(12),
        itemCount: count,
        itemBuilder: (context, reversed) {
          final index = count - 1 - reversed;
          if (index == 0) {
            return _bubble(theme, scheme.primaryContainer,
                Alignment.centerRight, 'Tu pedido', task.goal);
          }
          if (index <= lines.length) return _line(theme, lines[index - 1]);
          return ending[index - 1 - lines.length];
        },
      ),
    );
  }

  Widget _bubble(ThemeData theme, Color color, Alignment alignment,
          String label, String text) =>
      Align(
        alignment: alignment,
        child: Container(
          constraints:
              BoxConstraints(maxWidth: MediaQuery.sizeOf(context).width * 0.86),
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 10),
          decoration: BoxDecoration(
              color: color, borderRadius: BorderRadius.circular(14)),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label,
                style: theme.textTheme.labelSmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
            const SizedBox(height: 2),
            SelectableText(text),
          ]),
        ),
      );

  Widget _line(ThemeData theme, ForjaLogLine line) {
    final scheme = theme.colorScheme;
    if (line.level == 'tool') {
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: 3),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Icon(Icons.build_circle_outlined,
              size: 16, color: scheme.onSurfaceVariant),
          const SizedBox(width: 6),
          Expanded(
              child: Text(line.text,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style:
                      forjaMonospace.copyWith(color: scheme.onSurfaceVariant))),
        ]),
      );
    }
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Text(line.text,
          style: line.level == 'error' ? TextStyle(color: scheme.error) : null),
    );
  }

  Widget _actions(ThemeData theme, ForjaTask task) {
    final active = task.status.isActive;
    final acting = _controller.acting;
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_repeatFailure ?? _controller.failure case final failure?)
            ForjaFailureCard(failure, onSettings: _settings)
          else if (active && !_controller.connected)
            const ForjaOfflineNote(),
          if (active)
            OutlinedButton.icon(
              key: const Key('forja-cancel'),
              style: OutlinedButton.styleFrom(
                  foregroundColor: theme.colorScheme.error),
              onPressed: acting ? null : _cancel,
              icon: const Icon(Icons.stop_circle_outlined),
              label: Text(acting ? 'Frenando…' : 'Frenar'),
            )
          else ...[
            if (task.status != ForjaTaskStatus.succeeded)
              FilledButton.icon(
                key: const Key('forja-again'),
                style: forjaMainButton,
                onPressed: _repeating ? null : () => _again(task),
                icon: const Icon(Icons.refresh),
                label: Text(_repeating ? 'Enviando…' : 'Probar de nuevo'),
              )
            else if (task.hasChanges && task.revertedAt == null)
              FilledButton.icon(
                key: const Key('forja-see-result'),
                style: forjaMainButton,
                onPressed: () => _seeSite(task),
                icon: const Icon(Icons.phone_iphone_outlined),
                label: const Text('Ver cómo quedó'),
              ),
            if (task.hasChanges) ...[
              const SizedBox(height: 8),
              Row(children: [
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('forja-review'),
                    onPressed: _review,
                    icon: const Icon(Icons.difference_outlined, size: 18),
                    label: const Text('Ver cambios'),
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: OutlinedButton.icon(
                    key: const Key('forja-revert'),
                    onPressed: acting ? null : _revert,
                    icon: const Icon(Icons.undo, size: 18),
                    label: Text(acting ? 'Volviendo…' : 'Volver a antes'),
                  ),
                ),
              ]),
            ],
          ],
        ],
      ),
    );
  }
}
