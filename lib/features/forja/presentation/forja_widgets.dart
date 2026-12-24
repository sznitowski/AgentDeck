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
          'Terminada',
          scheme.tertiary
        ),
      ForjaTaskStatus.failed => (Icons.error_outline, 'Falló', scheme.error),
      ForjaTaskStatus.cancelled => (
          Icons.stop_circle_outlined,
          'Frenada',
          scheme.onSurfaceVariant
        ),
    };

/// A problem the owner can act on.
class ForjaErrorCard extends StatelessWidget {
  const ForjaErrorCard(this.message, {super.key, this.actions = const []});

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
