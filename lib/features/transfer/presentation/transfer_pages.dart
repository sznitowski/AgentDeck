import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/domain/profiles.dart';
import '../application/transfer_crypto.dart';
import '../application/transfer_service.dart';
import '../domain/transfer_models.dart';

/// Short name of this device for the package, such as "Windows".
String transferDeviceLabel() {
  if (Platform.isWindows) return 'Windows';
  if (Platform.isIOS) return 'iPhone';
  if (Platform.isAndroid) return 'Android';
  if (Platform.isMacOS) return 'Mac';
  return 'Linux';
}

String _clock(DateTime time) {
  final local = time.toLocal();
  return '${local.hour.toString().padLeft(2, '0')}:'
      '${local.minute.toString().padLeft(2, '0')}';
}

Future<String?> _connectedServerName(TransferService service) async {
  final id = service.connection?.connectedProfileId;
  if (id == null) return null;
  try {
    return (await service.servers.find(id))?.name;
  } catch (_) {
    return null;
  }
}

/// Prepares an encrypted package with this device's servers, secrets, host
/// keys and projects, and hands it over through the connected server or as
/// text to copy.
class SendConfigurationPage extends StatefulWidget {
  const SendConfigurationPage({super.key, required this.service});
  final TransferService service;

  @override
  State<SendConfigurationPage> createState() => _SendConfigurationPageState();
}

class _SendConfigurationPageState extends State<SendConfigurationPage> {
  TransferPackage? _package;
  String? _serverName;
  String? _message;
  String? _error;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _connectedServerName(widget.service).then((name) {
      if (mounted) setState(() => _serverName = name);
    });
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      await action();
    } on TransferFailure catch (failure) {
      _error = transferFailureMessage(failure);
    } catch (_) {
      _error = 'No pude preparar el paquete.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _prepare() => _run(() async {
        final package =
            await widget.service.prepare(device: transferDeviceLabel());
        if (mounted) setState(() => _package = package);
      });

  Future<void> _leave() => _run(() async {
        await widget.service.leaveOnServer(_package!.text);
        _message = 'Listo: el paquete quedó en $_serverName. En el otro '
            'dispositivo, conectate a ese servidor y tocá Ajustes › Recibir '
            'configuración.';
      });

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: _package!.text));
    if (!mounted) return;
    setState(() {
      _error = null;
      _message = 'Paquete copiado. Mandátelo (por ejemplo, en un mensaje a '
          'vos mismo), copialo en el otro dispositivo y tocá Recibir '
          'configuración › Pegar paquete.';
    });
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final package = _package;
    final bundle = package?.bundle;
    final withSecret =
        bundle?.servers.where((server) => server.secret != null).length ?? 0;
    return Scaffold(
      appBar: AppBar(title: const Text('Pasar configuración')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Card(
          color: theme.colorScheme.secondaryContainer,
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              'El paquete lleva tus servidores con sus contraseñas o claves '
              'privadas, las huellas que verificaste y tus proyectos. Va '
              'cifrado y solo se abre con el código que aparece acá, durante '
              '30 minutos. No compartas el código: con el paquete y el código '
              'se puede entrar a tus servidores.',
              style: TextStyle(color: theme.colorScheme.onSecondaryContainer),
            ),
          ),
        ),
        const SizedBox(height: 16),
        if (package == null)
          FilledButton.icon(
            key: const Key('transfer-prepare'),
            onPressed: _busy ? null : _prepare,
            icon: const Icon(Icons.lock_outline),
            label: Text(_busy ? 'Preparando…' : 'Preparar paquete'),
          )
        else ...[
          Text('Código para el otro dispositivo',
              style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          SelectableText(
            package.code,
            key: const Key('transfer-code'),
            textAlign: TextAlign.center,
            style: theme.textTheme.headlineMedium?.copyWith(
                fontFamily: 'monospace',
                letterSpacing: 2,
                color: theme.colorScheme.primary),
          ),
          const SizedBox(height: 8),
          Text(
            '${bundle!.servers.length} servidor(es), $withSecret con su clave, '
            'y ${bundle.projects.length} proyecto(s). Vence a las '
            '${_clock(bundle.expiresAt)}.',
            style: theme.textTheme.bodyMedium,
          ),
          const SizedBox(height: 16),
          if (_serverName != null)
            FilledButton.icon(
              key: const Key('transfer-leave'),
              onPressed: _busy ? null : _leave,
              icon: const Icon(Icons.cloud_upload_outlined),
              label: Text('Dejarlo en $_serverName'),
            ),
          const SizedBox(height: 8),
          OutlinedButton.icon(
            key: const Key('transfer-copy'),
            onPressed: _busy ? null : _copy,
            icon: const Icon(Icons.copy_all_outlined),
            label: const Text('Copiar paquete'),
          ),
          const SizedBox(height: 8),
          TextButton(
            key: const Key('transfer-again'),
            onPressed: _busy ? null : _prepare,
            child: const Text('Preparar otro (código nuevo)'),
          ),
        ],
        if (_message != null) ...[
          const SizedBox(height: 16),
          Text(_message!, key: const Key('transfer-message')),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!,
              key: const Key('transfer-error'),
              style: TextStyle(color: theme.colorScheme.error)),
        ],
      ]),
    );
  }
}

/// Opens a package from another device, shows what will change, and saves it
/// only when the owner confirms.
class ReceiveConfigurationPage extends StatefulWidget {
  const ReceiveConfigurationPage({super.key, required this.service});
  final TransferService service;

  @override
  State<ReceiveConfigurationPage> createState() =>
      _ReceiveConfigurationPageState();
}

class _ReceiveConfigurationPageState extends State<ReceiveConfigurationPage> {
  final _code = TextEditingController();
  String? _package;
  String? _mailboxName;
  String? _serverName;
  TransferPlan? _plan;
  String? _message;
  String? _error;
  bool _busy = false;
  bool _done = false;

  @override
  void initState() {
    super.initState();
    _connectedServerName(widget.service).then((name) {
      if (mounted) setState(() => _serverName = name);
    });
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() action) async {
    setState(() {
      _busy = true;
      _error = null;
      _message = null;
    });
    try {
      await action();
    } on TransferFailure catch (failure) {
      _error = transferFailureMessage(failure);
    } catch (_) {
      _error = 'No pude abrir el paquete.';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _fetch() => _run(() async {
        final name = await widget.service.newestOnServer();
        if (name == null) {
          throw const TransferFailure(TransferFailureKind.notFound);
        }
        final text = await widget.service.readFromServer(name);
        _package = text;
        _mailboxName = name;
        _plan = null;
        _message = 'Encontré el paquete en $_serverName. Escribí el código.';
      });

  Future<void> _paste() => _run(() async {
        final data = await Clipboard.getData(Clipboard.kTextPlain);
        final text = data?.text?.trim() ?? '';
        if (!text
            .replaceAll(RegExp(r'\s'), '')
            .startsWith(transferPackagePrefix)) {
          _error = 'El portapapeles no tiene un paquete de AgentDeck. Copialo '
              'entero (empieza con AGENTDECK1.).';
          return;
        }
        _package = text;
        _mailboxName = null;
        _plan = null;
        _message = 'Paquete pegado. Escribí el código.';
      });

  Future<void> _open() => _run(() async {
        final bundle = await widget.service.open(_package!, _code.text);
        final plan = await widget.service.plan(bundle);
        _plan = plan;
      });

  Future<void> _import() => _run(() async {
        final result = await widget.service.apply(_plan!);
        final mailbox = _mailboxName;
        if (mailbox != null) {
          try {
            await widget.service.removeFromServer(mailbox);
          } catch (_) {}
        }
        _done = true;
        final parts = [
          if (result.serversAdded > 0)
            '${result.serversAdded} servidor(es) nuevo(s)',
          if (result.serversUpdated > 0)
            '${result.serversUpdated} servidor(es) actualizado(s)',
          if (result.projectsAdded > 0)
            '${result.projectsAdded} proyecto(s) nuevo(s)',
          if (result.projectsUpdated > 0)
            '${result.projectsUpdated} proyecto(s) actualizado(s)',
        ];
        _message = 'Listo: ${parts.join(', ')}. '
            '${result.hostConflicts > 0 ? 'Revisá la huella de ${result.hostConflicts} servidor(es) en Servers. ' : ''}'
            'Conectate desde Servers o abrí Desarrollo.';
      });

  String _hostText(ServerImport item) => switch (item.host) {
        HostTrustChange.add =>
          'Usa la huella que verificaste en ${_plan!.bundle.device}.',
        HostTrustChange.same => 'La huella ya es de confianza acá.',
        HostTrustChange.conflict =>
          'La huella no coincide con la que confía este dispositivo: no se '
              'cambia y al conectar vas a ver el aviso.',
        HostTrustChange.none => 'Vas a aprobar la huella al conectar.',
      };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final plan = _plan;
    return Scaffold(
      appBar: AppBar(title: const Text('Recibir configuración')),
      body: ListView(padding: const EdgeInsets.all(16), children: [
        Text(
          'Traé los servidores, las claves y los proyectos que preparaste en '
          'otro dispositivo (por ejemplo, la app de Windows: Ajustes › Pasar '
          'configuración).',
          style: theme.textTheme.bodyMedium,
        ),
        const SizedBox(height: 16),
        Text('1. El paquete', style: theme.textTheme.titleMedium),
        const SizedBox(height: 8),
        if (_serverName != null)
          FilledButton.tonalIcon(
            key: const Key('transfer-fetch'),
            onPressed: _busy || _done ? null : _fetch,
            icon: const Icon(Icons.cloud_download_outlined),
            label: Text('Buscarlo en $_serverName'),
          ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          key: const Key('transfer-paste'),
          onPressed: _busy || _done ? null : _paste,
          icon: const Icon(Icons.content_paste_outlined),
          label: const Text('Pegar paquete'),
        ),
        if (_package != null) ...[
          const SizedBox(height: 16),
          Text('2. El código', style: theme.textTheme.titleMedium),
          const SizedBox(height: 8),
          TextField(
            key: const Key('transfer-code-input'),
            controller: _code,
            enabled: !_busy && !_done,
            textCapitalization: TextCapitalization.characters,
            autocorrect: false,
            enableSuggestions: false,
            decoration: const InputDecoration(
              labelText: 'Código de 16 caracteres',
              hintText: 'XXXX-XXXX-XXXX-XXXX',
            ),
            onSubmitted: (_) => _busy || _done ? null : _open(),
          ),
          const SizedBox(height: 8),
          FilledButton(
            key: const Key('transfer-open'),
            onPressed: _busy || _done ? null : _open,
            child: Text(_busy && plan == null ? 'Abriendo…' : 'Abrir paquete'),
          ),
        ],
        if (plan != null) ...[
          const SizedBox(height: 16),
          Text('3. Revisá y confirmá', style: theme.textTheme.titleMedium),
          Text('Desde ${plan.bundle.device}, preparado a las '
              '${_clock(plan.bundle.createdAt)}.'),
          for (final item in plan.servers)
            ListTile(
              key: Key('transfer-server-${item.incoming.id}'),
              leading: Icon(item.host == HostTrustChange.conflict
                  ? Icons.warning_amber_outlined
                  : Icons.dns_outlined),
              title: Text(item.incoming.name),
              subtitle: Text(
                '${item.incoming.username}@${item.incoming.host}:${item.incoming.port} · '
                '${item.change == TransferChange.add ? 'Nuevo' : 'Se actualiza'} · '
                '${item.incoming.secret == null ? 'sin clave' : item.incoming.method == SshAuthenticationMethod.privateKey ? 'con clave privada' : 'con contraseña'}\n'
                '${_hostText(item)}',
              ),
              isThreeLine: true,
            ),
          for (final item in plan.projects)
            ListTile(
              key: Key('transfer-project-${item.incoming.id}'),
              leading: const Icon(Icons.folder_outlined),
              title: Text(item.incoming.name),
              subtitle: Text(
                  '${item.change == TransferChange.add ? 'Nuevo' : 'Se actualiza'} · '
                  '${item.incoming.workingDirectory}'),
            ),
          const SizedBox(height: 8),
          FilledButton.icon(
            key: const Key('transfer-import'),
            onPressed: _busy || _done ? null : _import,
            icon: const Icon(Icons.download_done_outlined),
            label: const Text('Importar'),
          ),
        ],
        if (_message != null) ...[
          const SizedBox(height: 16),
          Text(_message!, key: const Key('transfer-message')),
        ],
        if (_error != null) ...[
          const SizedBox(height: 16),
          Text(_error!,
              key: const Key('transfer-error'),
              style: TextStyle(color: theme.colorScheme.error)),
        ],
      ]),
    );
  }
}
