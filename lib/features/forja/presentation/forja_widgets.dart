import 'dart:async';

import 'package:flutter/material.dart';

import '../domain/forja_api.dart';
import '../domain/forja_models.dart';

const forjaMonospace = TextStyle(
  fontFamily: 'monospace',
  fontFamilyFallback: ['Menlo', 'Courier', 'Consolas', 'Courier New'],
  fontSize: 12,
  height: 1.35,
);

String forjaDate(DateTime date) {
  final local = date.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  return '${two(local.day)}/${two(local.month)} '
      '${two(local.hour)}:${two(local.minute)}';
}

/// How long ago, or the date if it was over a week ago.
String forjaAgo(DateTime date) {
  final passed = DateTime.now().difference(date);
  if (passed.inMinutes < 1) return 'recién';
  if (passed.inHours < 1) return 'hace ${passed.inMinutes} min';
  if (passed.inDays < 1) return 'hace ${passed.inHours} h';
  if (passed.inDays < 7) {
    return passed.inDays == 1 ? 'ayer' : 'hace ${passed.inDays} días';
  }
  return forjaDate(date);
}

/// The main button of a screen: wide and tall enough for a thumb.
final forjaMainButton =
    FilledButton.styleFrom(minimumSize: const Size.fromHeight(48));

/// Background and text of the block that says how a task is going.
(Color, Color) forjaStatusBlock(ColorScheme scheme, ForjaTaskStatus status) =>
    switch (status) {
      ForjaTaskStatus.running => (
          scheme.primaryContainer,
          scheme.onPrimaryContainer
        ),
      ForjaTaskStatus.succeeded => (
          scheme.tertiaryContainer,
          scheme.onTertiaryContainer
        ),
      ForjaTaskStatus.failed => (
          scheme.errorContainer,
          scheme.onErrorContainer
        ),
      _ => (scheme.surfaceContainerHigh, scheme.onSurface),
    };

/// The state of a task as an icon on its colour. Without one, an invitation.
class ForjaStatusBadge extends StatelessWidget {
  const ForjaStatusBadge(this.status, {super.key});

  final ForjaTaskStatus? status;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final status = this.status;
    final (background, foreground) = status == null
        ? (scheme.surfaceContainerHigh, scheme.onSurfaceVariant)
        : forjaStatusBlock(scheme, status);
    final icon = status == null ? Icons.add : forjaStatus(scheme, status).$1;
    return AnimatedContainer(
      duration: const Duration(milliseconds: 500),
      width: 44,
      height: 44,
      decoration: BoxDecoration(
          color: background, borderRadius: BorderRadius.circular(12)),
      child: status == ForjaTaskStatus.running
          ? _Turning(child: Icon(icon, color: foreground))
          : Icon(icon, color: foreground),
    );
  }
}

/// Turns while an agent works, unless the phone asks for less motion.
class _Turning extends StatefulWidget {
  const _Turning({required this.child});

  final Widget child;

  @override
  State<_Turning> createState() => _TurningState();
}

class _TurningState extends State<_Turning>
    with SingleTickerProviderStateMixin {
  late final _turn =
      AnimationController(vsync: this, duration: const Duration(seconds: 2));

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context)) {
      _turn.stop();
    } else if (!_turn.isAnimating) {
      _turn.repeat();
    }
  }

  @override
  void dispose() {
    _turn.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      RotationTransition(turns: _turn, child: widget.child);
}

/// How a task is going, readable at arm's length.
class ForjaStatusHeader extends StatelessWidget {
  const ForjaStatusHeader(this.task, {super.key, this.labelKey});

  final ForjaTask task;
  final Key? labelKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (_, foreground) = forjaStatusBlock(theme.colorScheme, task.status);
    final running = task.status == ForjaTaskStatus.running;
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      Row(children: [
        ForjaStatusBadge(task.status),
        const SizedBox(width: 12),
        Expanded(
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(
                running && task.progress > 0
                    ? 'Trabajando ${task.progress}%'
                    : forjaStatus(theme.colorScheme, task.status).$2,
                key: labelKey,
                style: theme.textTheme.titleLarge
                    ?.copyWith(color: foreground, fontWeight: FontWeight.w600)),
            Text(
                task.status == ForjaTaskStatus.queued
                    ? 'Empieza cuando termine la anterior'
                    : 'Pedido ${forjaAgo(task.createdAt)}',
                style: TextStyle(color: foreground)),
          ]),
        ),
      ]),
      if (running) ...[
        const SizedBox(height: 14),
        ClipRRect(
          borderRadius: BorderRadius.circular(4),
          child: LinearProgressIndicator(
              key: const Key('forja-progress'),
              minHeight: 8,
              backgroundColor: Colors.black26,
              // Some agents cannot estimate it.
              value: task.progress > 0 ? task.progress / 100 : null),
        ),
      ],
    ]);
  }
}

/// Requests to start from, one tap away.
class ForjaIdeas extends StatelessWidget {
  const ForjaIdeas(this.ideas, {super.key, required this.controller});

  static const forNew = [
    'Una página para mi negocio, con horarios y contacto',
    'Un portfolio con mis trabajos',
    'Una invitación para un cumpleaños',
  ];
  static const forChange = [
    'Cambiá los colores y la letra',
    'Sumá un formulario de contacto',
    'Mejorá los textos',
  ];

  final List<String> ideas;
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: controller,
        builder: (context, _) => controller.text.isNotEmpty
            ? const SizedBox(height: 12)
            : SingleChildScrollView(
                key: const Key('forja-ideas'),
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(spacing: 8, children: [
                  for (final idea in ideas)
                    ActionChip(
                        label: Text(idea),
                        onPressed: () => controller.text = idea),
                ]),
              ),
      );
}

/// Icon, label and colour of a task's state, with the meanings Desarrollo uses.
(IconData, String, Color) forjaStatus(
        ColorScheme scheme, ForjaTaskStatus status) =>
    switch (status) {
      ForjaTaskStatus.queued => (
          Icons.schedule,
          'En cola',
          scheme.onSurfaceVariant
        ),
      ForjaTaskStatus.running => (
          Icons.autorenew,
          'Trabajando',
          scheme.primary
        ),
      ForjaTaskStatus.succeeded => (
          Icons.check_circle_outline,
          'Listo',
          scheme.tertiary
        ),
      ForjaTaskStatus.failed => (Icons.error_outline, 'Falló', scheme.error),
      ForjaTaskStatus.cancelled => (
          Icons.stop_circle_outlined,
          'Frenado',
          scheme.onSurfaceVariant
        ),
    };

/// A problem the owner can act on.
class ForjaErrorCard extends StatelessWidget {
  const ForjaErrorCard(this.message,
      {super.key, this.title, this.actions = const []});

  final String? title;
  final String message;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      key: const Key('forja-error'),
      color: scheme.errorContainer,
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (title != null) ...[
              Text(title!,
                  style: TextStyle(
                      color: scheme.onErrorContainer,
                      fontWeight: FontWeight.w600)),
              const SizedBox(height: 6),
            ],
            Text(message, style: TextStyle(color: scheme.onErrorContainer)),
            if (actions.isNotEmpty) ...[
              const SizedBox(height: 8),
              Wrap(spacing: 8, children: actions),
            ],
          ],
        ),
      ),
    );
  }
}

/// What failed when talking to Forja, what to do, and the button to do it.
class ForjaFailureCard extends StatelessWidget {
  const ForjaFailureCard(this.failure,
      {super.key, this.note, this.onRetry, this.onSettings});

  final ForjaFailure failure;

  /// Added to the explanation.
  final String? note;
  final VoidCallback? onRetry;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) => ForjaErrorCard(
        [failure.message, if (note != null) note!].join('\n'),
        title: failure.title,
        actions: [
          if (onRetry != null)
            TextButton(
                key: const Key('forja-retry'),
                onPressed: onRetry,
                child: const Text('Reintentar')),
          // A wrong address looks just like having no connection.
          if (onSettings != null &&
              (failure.needsSettings ||
                  failure.kind == ForjaFailureKind.unreachable))
            TextButton(
                key: const Key('forja-fix-settings'),
                onPressed: onSettings,
                child: const Text('Configurar')),
        ],
      );
}

/// Shown while live updates are being retried.
class ForjaOfflineNote extends StatelessWidget {
  const ForjaOfflineNote({super.key});

  @override
  Widget build(BuildContext context) => Padding(
        key: const Key('forja-offline'),
        padding: const EdgeInsets.symmetric(vertical: 6),
        child: Row(children: [
          Icon(Icons.cloud_off_outlined,
              size: 16, color: Theme.of(context).colorScheme.secondary),
          const SizedBox(width: 8),
          const Expanded(child: Text('Sin conexión en vivo. Reintentando…')),
        ]),
      );
}

/// Any error as something to show. Parallel calls fail together, usually for
/// the same reason.
ForjaFailure forjaFailure(Object error) => switch (error) {
      ForjaFailure failure => failure,
      ParallelWaitError(:final Record errors) => _firstFailure(errors),
      _ => const ForjaFailure(ForjaFailureKind.badReply),
    };

ForjaFailure _firstFailure(Record errors) {
  final all = switch (errors) {
    (AsyncError? a, AsyncError? b) => [a, b],
    (AsyncError? a, AsyncError? b, AsyncError? c) => [a, b, c],
    _ => const <AsyncError?>[],
  };
  for (final item in all) {
    if (item?.error case ForjaFailure failure) return failure;
  }
  return const ForjaFailure(ForjaFailureKind.badReply);
}
