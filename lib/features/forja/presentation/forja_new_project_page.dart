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
  final _goal = TextEditingController();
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
    _goal.dispose();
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
        description: '',
        kind: kind,
        source: source,
      );
      if (!mounted) return;
      final goal = _goal.text.trim();
      await Navigator.of(context).pushReplacement<void, void>(MaterialPageRoute(
          builder: (_) => ForjaProjectPage(
              service: widget.service, project: project, request: goal)));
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
              decoration: const InputDecoration(
                  labelText: 'Nombre del proyecto', counterText: ''),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('forja-project-goal'),
              controller: _goal,
              maxLength: 8000,
              minLines: 3,
              maxLines: 10,
              textCapitalization: TextCapitalization.sentences,
              decoration: const InputDecoration(
                  labelText: 'Qué querés que haga',
                  alignLabelWithHint: true,
                  counterText: ''),
            ),
            ForjaIdeas(ForjaIdeas.forNew, controller: _goal),
            const SizedBox(height: 4),
            DropdownButtonFormField<String>(
              // The default is only known once the templates arrive.
              key: Key('forja-source-${_templates == null}'),
              initialValue: _source,
              isExpanded: true,
              decoration: InputDecoration(
                  labelText: 'Empezar con',
                  helperText: _sourceHint(),
                  helperMaxLines: 4),
              items: [
                for (final template in _templates ?? <ForjaTemplate>[])
                  _option('template:${template.id}', template.name),
                _option('blank', 'En blanco'),
                _option('git', 'Un repositorio de Git'),
                if (widget.projects.isNotEmpty)
                  _option('project', 'Una copia de otro proyecto'),
              ],
              onChanged: _busy
                  ? null
                  : (value) => setState(() => _source = value ?? _source),
            ),
            const SizedBox(height: 12),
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
                    const InputDecoration(labelText: 'Proyecto para copiar'),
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
            ListenableBuilder(
              listenable: _goal,
              builder: (_, __) => FilledButton(
                key: const Key('forja-create-project'),
                style: forjaMainButton,
                onPressed: _busy ? null : _create,
                child: Text(_busy
                    ? 'Creando…'
                    : _goal.text.trim().isEmpty
                        ? 'Crear proyecto'
                        : 'Crear y empezar'),
              ),
            ),
          ],
        ),
      ),
    );
  }

  DropdownMenuItem<String> _option(String value, String title) =>
      DropdownMenuItem(
          value: value,
          child: Text(title,
              key: Key('forja-source-$value'),
              overflow: TextOverflow.ellipsis));

  String? _sourceHint() => switch (_source) {
        'blank' => 'Sin archivos: los escribe el agente.',
        'git' => 'Trae los archivos de un repositorio público tuyo.',
        'project' => 'No se copian sus variables ni sus dominios.',
        final value => _templates
            ?.where((template) => 'template:${template.id}' == value)
            .firstOrNull
            ?.description,
      };
}
