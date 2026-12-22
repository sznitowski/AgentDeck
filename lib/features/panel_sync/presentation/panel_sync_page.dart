import 'dart:io';

import 'package:flutter/material.dart';

import '../../../core/domain/profiles.dart';
import '../application/panel_sync_planner.dart';
import '../application/panel_sync_service.dart';
import '../domain/panel_sync_repositories.dart';

/// Settings › Panel web: pair with the owner's panel and import its servers
/// and projects after reviewing what would change.
class PanelSyncPage extends StatefulWidget {
  const PanelSyncPage({super.key, required this.service, this.platform});

  final PanelSyncService service;

  /// `ios` or `android`; defaults to the running platform.
  final String? platform;

  @override
  State<PanelSyncPage> createState() => _PanelSyncPageState();
}

class _PanelSyncPageState extends State<PanelSyncPage> {
  final _url = TextEditingController();
  final _code = TextEditingController();
  final _deviceName =
      TextEditingController(text: Platform.isAndroid ? 'Android' : 'iPhone');

  PanelConnection? _connection;
  bool _paired = false;
  bool _busy = true;
  String? _message;
  PanelSyncPlan? _plan;
  final _declined = <String>{};
  PanelApplyResult? _result;

  @override
  void initState() {
    super.initState();
    _loadConnection();
  }

  @override
  void dispose() {
    _url.dispose();
    _code.dispose();
    _deviceName.dispose();
    super.dispose();
  }

  Future<void> _loadConnection() async {
    final connection = await widget.service.current();
    final paired = await widget.service.hasToken();
    if (!mounted) return;
    setState(() {
      _connection = connection;
      _paired = paired;
      _busy = false;
      if (connection != null && _url.text.isEmpty)
        _url.text = connection.origin;
    });
  }

  Future<void> _pair() async {
    setState(() {
      _busy = true;
      _message = null;
      _result = null;
    });
    final status = await widget.service.pair(_url.text, _code.text,
        deviceName: _deviceName.text.trim().isEmpty
            ? 'iPhone'
            : _deviceName.text.trim(),
        platform: widget.platform ?? (Platform.isAndroid ? 'android' : 'ios'));
    _code.clear();
    if (status != PanelCallStatus.ok) {
      if (mounted) {
        setState(() {
          _busy = false;
          _message = panelStatusText(status);
        });
      }
      return;
    }
    await _loadConnection();
    await _preview();
  }

  Future<void> _preview() async {
    setState(() {
      _busy = true;
      _message = null;
      _plan = null;
      _result = null;
      _declined.clear();
    });
    final preview = await widget.service.preview();
    if (!mounted) return;
    if (preview.status == PanelCallStatus.unauthorized) {
      await _loadConnection();
    }
    setState(() {
      _busy = false;
      _plan = preview.plan;
      _message = preview.status == PanelCallStatus.ok
          ? null
          : panelStatusText(preview.status);
    });
  }

  Future<void> _apply() async {
    final plan = _plan;
    if (plan == null) return;
    setState(() => _busy = true);
    try {
      final result =
          await widget.service.apply(plan, declined: Set.of(_declined));
      await _loadConnection();
      if (!mounted) return;
      setState(() {
        _busy = false;
        _plan = null;
        _result = result;
      });
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _message =
            'No se pudo guardar la importación en este dispositivo. Revisá el '
            'espacio disponible e intentá de nuevo.';
      });
    }
  }

  Future<void> _unlink() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Desvincular este dispositivo?'),
        content: const Text(
            'Los servidores y proyectos importados se quedan en este '
            'dispositivo. Para volver a actualizar vas a necesitar un código '
            'nuevo del panel.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Desvincular')),
        ],
      ),
    );
    if (confirmed != true) return;
    await widget.service.unlink();
    await _loadConnection();
    if (mounted) {
      setState(() {
        _plan = null;
        _result = null;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Panel web')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (_busy) const LinearProgressIndicator(),
            if (!_paired) ..._pairingForm(theme) else _linkedCard(theme),
            if (_message != null)
              Card(
                key: const Key('panel-message'),
                color: theme.colorScheme.errorContainer,
                child: Padding(
                    padding: const EdgeInsets.all(16), child: Text(_message!)),
              ),
            if (_plan != null) ..._planView(_plan!, theme),
            if (_result != null) _resultCard(_result!, theme),
          ],
        ),
      ),
    );
  }

  List<Widget> _pairingForm(ThemeData theme) => [
        Text(
            'Prepará servidores y proyectos en el panel web y traelos a este '
            'dispositivo. Las claves SSH no viajan: se configuran acá.',
            style: theme.textTheme.bodyMedium),
        if (_connection != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
                'Este dispositivo ya no está vinculado con ${_connection!.origin}. '
                'Generá un código nuevo en el panel.',
                key: const Key('panel-revoked')),
          ),
        TextField(
          key: const Key('panel-url'),
          controller: _url,
          keyboardType: TextInputType.url,
          autocorrect: false,
          enableSuggestions: false,
          decoration: const InputDecoration(
              labelText: 'Dirección del panel',
              hintText: 'https://tu-vps.tu-red.ts.net'),
        ),
        TextField(
          key: const Key('panel-code'),
          controller: _code,
          autocorrect: false,
          enableSuggestions: false,
          textCapitalization: TextCapitalization.characters,
          decoration: const InputDecoration(
              labelText: 'Código de vinculación',
              hintText: 'ABCD-EFGH-IJKL-MNOP',
              helperText: 'Lo generás en el panel, en Dispositivos. Sirve una '
                  'vez y vence a los 10 minutos.'),
        ),
        TextField(
          key: const Key('panel-device-name'),
          controller: _deviceName,
          decoration: const InputDecoration(
              labelText: 'Nombre de este dispositivo en el panel'),
        ),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('panel-pair'),
          onPressed: _busy ? null : _pair,
          child: const Text('Vincular y revisar'),
        ),
      ];

  Widget _linkedCard(ThemeData theme) {
    final connection = _connection!;
    final last = connection.lastSyncAt;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Vinculado con ${connection.origin}',
                style: theme.textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(last == null
                ? 'Todavía no importaste nada.'
                : 'Última importación: ${last.toLocal()} '
                    '(revisión ${connection.lastRevision}).'),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton(
                key: const Key('panel-refresh'),
                onPressed: _busy ? null : _preview,
                child: const Text('Buscar cambios'),
              ),
              TextButton(
                key: const Key('panel-unlink'),
                onPressed: _busy ? null : _unlink,
                child: const Text('Desvincular'),
              ),
            ]),
          ],
        ),
      ),
    );
  }

  List<Widget> _planView(PanelSyncPlan plan, ThemeData theme) {
    final pending = plan.servers
            .where((c) => c.action != PanelChangeAction.unchanged)
            .length +
        plan.projects
            .where((c) => c.action != PanelChangeAction.unchanged)
            .length +
        plan.detachments.length;
    return [
      const SizedBox(height: 16),
      Text('Servidores', style: theme.textTheme.titleMedium),
      if (plan.servers.isEmpty) const Text('El panel no tiene servidores.'),
      for (final change in plan.servers) _serverTile(change),
      const SizedBox(height: 12),
      Text('Proyectos', style: theme.textTheme.titleMedium),
      if (plan.projects.isEmpty) const Text('El panel no tiene proyectos.'),
      for (final change in plan.projects) _projectTile(change),
      for (final detachment in plan.detachments)
        ListTile(
          leading: const Icon(Icons.link_off),
          title: Text(detachment.localName ?? 'Registro eliminado'),
          subtitle: const Text('Eliminado en el panel. Se conserva en este '
              'dispositivo y deja de actualizarse.'),
        ),
      const SizedBox(height: 16),
      if (pending == 0)
        const Text('Ya está todo al día.', key: Key('panel-up-to-date'))
      else
        FilledButton(
          key: const Key('panel-apply'),
          onPressed: _busy ? null : _apply,
          child: Text(
              pending == 1 ? 'Importar 1 cambio' : 'Importar $pending cambios'),
        ),
    ];
  }

  Widget _serverTile(PanelServerChange change) {
    final panel = change.panel;
    final address = '${panel.username}@${panel.host}:${panel.port}';
    final lines = <String>[address];
    switch (change.action) {
      case PanelChangeAction.create:
        lines.add('Nuevo. Vas a configurar su acceso SSH en Servers.');
      case PanelChangeAction.update:
        lines.add('Se actualiza: ${_fields(change.changedFields)}.');
      case PanelChangeAction.unchanged:
        lines.add('Sin cambios.');
      case PanelChangeAction.associate:
        lines.add('Coincide con «${change.local!.name}» de este dispositivo.');
    }
    if (change.keepsLocalMethod) {
      lines.add('El panel espera ${_method(panel.authenticationMethod)}; se '
          'conserva ${_method(change.local!.authenticationMethod)} con la '
          'credencial de este dispositivo.');
    }
    return _changeTile(
        id: panel.id,
        title: panel.name,
        lines: lines,
        action: change.action,
        associateLabel: 'Asociar y conservar su credencial');
  }

  Widget _projectTile(PanelProjectChange change) {
    final panel = change.panel;
    final lines = <String>[
      '${change.serverName}: ${panel.path}',
      if (panel.branch != null) 'Rama ${panel.branch}',
      if (panel.preferredAgent != null)
        'Agente preferido: ${preferredAgentLabel(panel.preferredAgent!)} '
            '(se confirma al '
            'detectarlo)',
    ];
    switch (change.action) {
      case PanelChangeAction.create:
        lines.add('Nuevo.');
      case PanelChangeAction.update:
        lines.add('Se actualiza: ${_fields(change.changedFields)}.');
      case PanelChangeAction.unchanged:
        lines.add('Sin cambios.');
      case PanelChangeAction.associate:
        lines.add('Coincide con «${change.local!.name}» de este dispositivo.');
    }
    return _changeTile(
        id: panel.id,
        title: panel.name,
        lines: lines,
        action: change.action,
        associateLabel: 'Asociar con el proyecto existente');
  }

  Widget _changeTile({
    required String id,
    required String title,
    required List<String> lines,
    required PanelChangeAction action,
    required String associateLabel,
  }) {
    final icon = switch (action) {
      PanelChangeAction.create => Icons.add_circle_outline,
      PanelChangeAction.update => Icons.sync,
      PanelChangeAction.unchanged => Icons.check_circle_outline,
      PanelChangeAction.associate => Icons.link,
    };
    return Column(
      key: Key('panel-change-$id'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: Icon(icon),
          title: Text(title),
          subtitle: Text(lines.join('\n')),
        ),
        if (action == PanelChangeAction.associate)
          SwitchListTile(
            key: Key('panel-associate-$id'),
            contentPadding: const EdgeInsets.only(left: 40),
            title: Text(associateLabel),
            subtitle: _declined.contains(id)
                ? const Text('Se importa como registro separado.')
                : null,
            value: !_declined.contains(id),
            onChanged: _busy
                ? null
                : (value) => setState(
                    () => value ? _declined.remove(id) : _declined.add(id)),
          ),
      ],
    );
  }

  Widget _resultCard(PanelApplyResult result, ThemeData theme) {
    final parts = [
      if (result.created > 0) '${result.created} nuevos',
      if (result.updated > 0) '${result.updated} actualizados',
      if (result.associated > 0) '${result.associated} asociados',
      if (result.detached > 0) '${result.detached} desvinculados',
    ];
    return Card(
      key: const Key('panel-result'),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text('Importación lista', style: theme.textTheme.titleMedium),
            Text(parts.isEmpty ? 'Sin cambios.' : '${parts.join(', ')}.'),
            const SizedBox(height: 4),
            const Text('Encontralos en Servers y Projects.'),
            if (result.serversMissingCredential > 0)
              Text(
                  result.serversMissingCredential == 1
                      ? '1 servidor necesita que configures su acceso SSH.'
                      : '${result.serversMissingCredential} servidores '
                          'necesitan que configures su acceso SSH.',
                  key: const Key('panel-missing-credentials')),
          ],
        ),
      ),
    );
  }
}

String panelStatusText(PanelCallStatus status) => switch (status) {
      PanelCallStatus.ok => '',
      PanelCallStatus.insecureUrl =>
        'Usá una dirección https:// sin ruta (http:// solo para localhost).',
      PanelCallStatus.unreachable =>
        'No se pudo conectar con el panel. Revisá la dirección y tu conexión.',
      PanelCallStatus.invalidCode =>
        'El código no es válido, ya se usó o venció. Generá uno nuevo en el '
            'panel.',
      PanelCallStatus.unauthorized =>
        'Este dispositivo ya no está vinculado: el panel lo revocó. Generá un '
            'código nuevo.',
      PanelCallStatus.rateLimited => 'Demasiados intentos. Esperá un minuto.',
      PanelCallStatus.rejected ||
      PanelCallStatus.invalidResponse =>
        'El panel respondió algo inesperado. Revisá que la dirección sea la '
            'del panel de AgentDeck.',
    };

String _fields(List<String> fields) => fields
    .map((f) => switch (f) {
          'name' => 'nombre',
          'host' => 'host',
          'port' => 'puerto',
          'username' => 'usuario',
          'environment' => 'entorno',
          'authMethod' => 'método SSH',
          'server' => 'servidor',
          'path' => 'ruta',
          'repository' => 'repositorio',
          'branch' => 'rama',
          'preferredAgent' => 'agente preferido',
          _ => f,
        })
    .join(', ');

String _method(SshAuthenticationMethod method) =>
    method == SshAuthenticationMethod.privateKey
        ? 'clave privada'
        : 'contraseña';
