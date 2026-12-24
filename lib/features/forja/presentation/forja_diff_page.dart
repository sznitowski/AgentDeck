import 'package:flutter/material.dart';

import '../../../core/domain/git.dart';
import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import '../domain/forja_diff_files.dart';
import 'forja_settings_page.dart';
import 'forja_widgets.dart';

/// What a task changed, file by file.
class ForjaDiffPage extends StatefulWidget {
  const ForjaDiffPage({super.key, required this.service, required this.taskId});

  final ForjaService service;
  final String taskId;

  @override
  State<ForjaDiffPage> createState() => _ForjaDiffPageState();
}

class _ForjaDiffPageState extends State<ForjaDiffPage> {
  List<GitDiff>? _files;
  bool _truncated = false;
  ForjaFailure? _failure;
  final _closed = <int>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => _failure = null);
    try {
      final diff = await (await widget.service.api()).diff(widget.taskId);
      final files = parseForjaDiff(diff.diff);
      if (!mounted) return;
      setState(() {
        _files = files;
        _truncated = diff.truncated;
      });
    } on ForjaFailure catch (failure) {
      if (mounted) setState(() => _failure = failure);
    }
  }

  Future<void> _settings() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => ForjaSettingsPage(service: widget.service)));
    if (mounted) await _load();
  }

  @override
  Widget build(BuildContext context) {
    final files = _files;
    final failure = _failure;
    return Scaffold(
      appBar: AppBar(title: const Text('Cambios')),
      body: SafeArea(
        child: failure != null
            ? ListView(padding: const EdgeInsets.all(20), children: [
                ForjaFailureCard(failure, onRetry: _load, onSettings: _settings)
              ])
            : files == null
                ? const Center(child: CircularProgressIndicator())
                : _list(files),
      ),
    );
  }

  Widget _list(List<GitDiff> files) {
    final theme = Theme.of(context);
    final rows = <Widget Function()>[
      () => Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
                files.isEmpty
                    ? 'No cambió ningún archivo.'
                    : files.length == 1
                        ? '1 archivo'
                        : '${files.length} archivos',
                style: theme.textTheme.titleMedium),
          ),
      if (_truncated)
        () => const Padding(
              padding: EdgeInsets.only(bottom: 8),
              child: Text('Son muchos cambios: se muestra solo el principio.'),
            ),
      for (final (index, file) in files.indexed) ...[
        () => _header(theme, index, file),
        if (!_closed.contains(index)) ...[
          if (file.hunks.isEmpty)
            () => const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('Sin texto para mostrar.'),
                ),
          for (final hunk in file.hunks) ...[
            () => Padding(
                  padding: const EdgeInsets.fromLTRB(6, 8, 6, 2),
                  child: Text(hunk.header,
                      style: forjaMonospace.copyWith(
                          color: theme.colorScheme.outline)),
                ),
            for (final line in hunk.lines) () => _line(theme, line),
          ],
          if (file.isTruncated)
            () => const Padding(
                  padding: EdgeInsets.all(8),
                  child: Text('El archivo sigue: se muestra el principio.'),
                ),
        ],
      ],
    ];
    // Built on demand: a task can change thousands of lines.
    return ListView.builder(
      key: const Key('forja-diff'),
      padding: const EdgeInsets.all(12),
      itemCount: rows.length,
      itemBuilder: (_, index) => rows[index](),
    );
  }

  Widget _header(ThemeData theme, int index, GitDiff file) => Card(
        margin: const EdgeInsets.only(top: 8),
        child: ListTile(
          dense: true,
          title: Text(file.filePath, style: forjaMonospace),
          subtitle: Text('+${file.additions}  −${file.deletions}'),
          trailing: Icon(
              _closed.contains(index) ? Icons.expand_more : Icons.expand_less),
          onTap: () => setState(() {
            if (!_closed.remove(index)) _closed.add(index);
          }),
        ),
      );

  Widget _line(ThemeData theme, GitDiffLine line) {
    final scheme = theme.colorScheme;
    final (sign, color, background) = switch (line.type) {
      GitDiffLineType.addition => (
          '+',
          scheme.onTertiaryContainer,
          scheme.tertiaryContainer.withValues(alpha: 0.45)
        ),
      GitDiffLineType.deletion => (
          '−',
          scheme.onErrorContainer,
          scheme.errorContainer.withValues(alpha: 0.45)
        ),
      _ => (' ', scheme.onSurfaceVariant, Colors.transparent),
    };
    return Container(
      color: background,
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
      child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
        SizedBox(
            width: 14,
            child: Text(sign, style: forjaMonospace.copyWith(color: color))),
        Expanded(
            child: Text(line.content,
                style: forjaMonospace.copyWith(color: color))),
      ]),
    );
  }
}
