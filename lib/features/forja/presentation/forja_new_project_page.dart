import 'package:flutter/material.dart';

import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_project_page.dart';
import 'forja_settings_page.dart';
import 'forja_widgets.dart';

class ForjaNewProjectPage extends StatefulWidget {
  const ForjaNewProjectPage(
      {super.key, required this.service, this.projects = const []});

  final ForjaService service;

  /// Projects whose files can be copied.
  final List<ForjaProject> projects;

  @override
  State<ForjaNewProjectPage> createState() => _ForjaNewProjectPageState();
}

class _ForjaNewProjectPageState extends State<ForjaNewProjectPage> {
  final _name = TextEditingController();
  final _description = TextEditingController();
  final _url = TextEditingController();
  List<ForjaTemplate>? _templates;

  /// `blank`, `git`, `project` or `template:<id>`.
  String _source = 'blank';
  String? _copied;
  bool _busy = false;

  /// Something to complete in the form.
  String? _error;
  ForjaFailure? _failure;

  /// The failure was in creating it, not in reading the templates.
  bool _sent = false;

  @override
  void initState() {
    super.initState();
    _loadTemplates();
  }

  @override
  void dispose() {
    _name.dispose();
    _description.dispose();
    _url.dispose();
    super.dispose();
  }

  Future<void> _loadTemplates() async {
    try {
      final templates = await (await widget.service.api()).templates();
      if (!mounted) return;
      setState(() {
        // The ones that work right away go first, as on the web.
        _templates = [
          ...templates.where((template) => template.kind != 'app'),
          ...templates.where((template) => template.kind == 'app'),
        ];
        if (_source == 'blank' && _templates!.isNotEmpty) {
          _source = 'template:${_templates!.first.id}';
        }
      });
    } on ForjaFailure catch (failure) {
      if (mounted) setState(() => _failure = failure);
    }
  }

  Future<void> _settings() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => ForjaSettingsPage(service: widget.service)));
    if (!mounted) return;
    setState(() => _failure = null);
    if (_templates == null) await _loadTemplates();
  }

  Future<void> _create() async {
    final name = _name.text.trim();
    final url = _url.text.trim();
    if (name.isEmpty || (_source == 'git' && url.isEmpty)) {
      setState(() => _error = name.isEmpty
          ? 'Escribí un nombre.'
          : 'Escribí la dirección del repositorio.');
      return;
    }
    final copied = _copied ?? widget.projects.firstOrNull?.id;
    final (source, kind) = switch (_source) {
      'git' => (ForjaSource.git(url), 'site'),
      'project' => (
          ForjaSource.project(copied!),
          widget.projects.firstWhere((project) => project.id == copied).kind
        ),
      final value when value.startsWith('template:') => (
          ForjaSource.template(value.substring(9)),
          _templates!
              .firstWhere((template) => template.id == value.substring(9))
              .kind
        ),
      _ => (const ForjaSource.blank(), 'site'),
    };
    setState(() {
      _busy = true;
      _error = null;
      _failure = null;
      _sent = true;
    });
    try {
      final project = await (await widget.service.api()).createProject(
        name: name,
        description: _description.text.trim(),
        kind: kind,
        source: source,
      );
      if (!mounted) return;
      await Navigator.of(context).pushReplacement<void, void>(MaterialPageRoute(
          builder: (_) =>
              ForjaProjectPage(service: widget.service, project: project)));
    } on ForjaFailure catch (failure) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _failure = failure;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Nuevo proyecto')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            TextField(
              key: const Key('forja-project-name'),
              controller: _name,
              maxLength: 80,
              textCapitalization: TextCapitalization.sentences,
              decoration:
                  const InputDecoration(labelText: 'Nombre', counterText: ''),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('forja-project-description'),
              controller: _description,
              maxLength: 500,
              minLines: 2,
              maxLines: 5,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                  labelText: 'Descripción (opcional)',
                  helperText: 'Los agentes la leen en cada tarea.',
                  counterText: ''),
            ),
            const SizedBox(height: 20),
            Text('Con qué empezar', style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            RadioGroup<String>(
              groupValue: _source,
              onChanged: (value) {
                if (!_busy && value != null) setState(() => _source = value);
              },
              child: Column(children: [
                for (final template in _templates ?? <ForjaTemplate>[])
                  _option('template:${template.id}', template.name,
                      template.description),
                _option('blank', 'En blanco',
                    'Sin archivos: los escribe el agente.'),
                _option('git', 'Desde Git',
                    'Trae los archivos de un repositorio público tuyo.'),
                if (widget.projects.isNotEmpty)
                  _option('project', 'Copiar un sitio tuyo',
                      'Empieza con los archivos de otro proyecto.'),
              ]),
            ),
            if (_source == 'git')
              TextField(
                key: const Key('forja-project-url'),
                controller: _url,
                keyboardType: TextInputType.url,
                autocorrect: false,
                enableSuggestions: false,
                decoration: const InputDecoration(
                    labelText: 'Dirección del repositorio',
                    hintText: 'https://github.com/usuario/sitio'),
              ),
            if (_source == 'project')
              DropdownButtonFormField<String>(
                key: const Key('forja-project-copy'),
                initialValue: _copied ?? widget.projects.first.id,
                isExpanded: true,
                decoration:
                    const InputDecoration(labelText: 'Sitio para copiar'),
                items: [
                  for (final project in widget.projects)
                    DropdownMenuItem(
                        value: project.id,
                        child: Text(project.name,
                            overflow: TextOverflow.ellipsis)),
                ],
                onChanged: (value) => setState(() => _copied = value),
              ),
            const SizedBox(height: 16),
            if (_error != null) ForjaErrorCard(_error!),
            if (_failure case final failure?)
              ForjaFailureCard(failure,
                  onSettings: _settings,
                  // The answer may be what got lost, not the request.
                  note: _sent && failure.kind == ForjaFailureKind.unreachable
                      ? 'Antes de repetirlo, fijate si el proyecto ya aparece '
                          'en la lista.'
                      : null),
            FilledButton(
              key: const Key('forja-create-project'),
              onPressed: _busy ? null : _create,
              child: Text(_busy ? 'Creando…' : 'Crear proyecto'),
            ),
          ],
        ),
      ),
    );
  }

  Widget _option(String value, String title, String detail) =>
      RadioListTile<String>(
        key: Key('forja-source-$value'),
        value: value,
        contentPadding: EdgeInsets.zero,
        title: Text(title),
        subtitle: detail.isEmpty ? null : Text(detail),
      );
}
