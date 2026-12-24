import 'package:flutter/material.dart';

import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import 'forja_widgets.dart';

/// Settings › Forja: the server's address and the access token.
class ForjaSettingsPage extends StatefulWidget {
  const ForjaSettingsPage({super.key, required this.service});

  final ForjaService service;

  @override
  State<ForjaSettingsPage> createState() => _ForjaSettingsPageState();
}

class _ForjaSettingsPageState extends State<ForjaSettingsPage> {
  final _address = TextEditingController();
  final _token = TextEditingController();
  String? _saved;
  bool _hasToken = false;
  bool _busy = true;
  String? _error;
  ForjaFailure? _failure;
  String? _result;

  /// Outcome of the test notice: what is missing, or empty if it was sent.
  String? _notice;
  bool _testing = false;

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _address.dispose();
    _token.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    String? address;
    var hasToken = false;
    String? error;
    try {
      address = await widget.service.address();
      hasToken = await widget.service.hasToken();
    } catch (_) {
      error = 'No pude leer la configuración guardada en este dispositivo.';
    }
    if (!mounted) return;
    setState(() {
      _saved = address;
      _hasToken = hasToken;
      _busy = false;
      if (error != null) _error = error;
      if (address != null) _address.text = address;
    });
  }

  Future<void> _save() async {
    final origin = ForjaService.normalizeAddress(_address.text);
    setState(() {
      _error = null;
      _failure = null;
      _result = null;
    });
    if (origin == null) {
      setState(() => _error = 'Escribí una dirección como '
          'https://forja.tu-red.ts.net, sin nada después. Tiene que ser https.');
      return;
    }
    if (_token.text.trim().isEmpty && !(_hasToken && origin == _saved)) {
      setState(() => _error = _hasToken
          ? 'Cambiaste la dirección: volvé a pegar el token. Así nunca se '
              'manda a un servidor equivocado.'
          : 'Falta el token.');
      return;
    }
    setState(() => _busy = true);
    try {
      final scope = await widget.service.save(origin, _token.text);
      _token.clear();
      _result = switch (scope) {
        null => 'Guardado, pero ahora no pude llegar a Forja. Revisá que '
            'Tailscale esté conectado y que la dirección esté bien, y tocá '
            'Guardar y probar de nuevo.',
        'write' => 'Conectado a Forja.',
        _ => 'Conectado, pero el token es de solo lectura: podés mirar, no '
            'pedir ni cambiar nada.',
      };
    } on ForjaFailure catch (failure) {
      if (failure.kind == ForjaFailureKind.unauthorized) {
        _error = 'Forja no aceptó ese token. Revisá que esté completo o creá '
            'otro. No se guardó nada.';
      } else {
        _failure = failure;
      }
    } catch (_) {
      _error = 'No pude guardar en este dispositivo. Intentá de nuevo.';
    }
    await _load();
  }

  Future<void> _testNotice() async {
    setState(() {
      _testing = true;
      _notice = null;
      _failure = null;
    });
    try {
      _notice = await (await widget.service.api()).testNotice() ?? '';
    } catch (error) {
      _failure = forjaFailure(error);
    }
    if (mounted) setState(() => _testing = false);
  }

  Future<void> _forget() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('¿Quitar Forja de este dispositivo?'),
        content: const Text('Se borran la dirección y el token guardados acá. '
            'Tus proyectos no cambian. Para que el token deje de servir, '
            'eliminalo también en la web de Forja.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(context, false),
              child: const Text('Cancelar')),
          FilledButton(
              key: const Key('forja-forget-confirm'),
              onPressed: () => Navigator.pop(context, true),
              child: const Text('Quitar')),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _busy = true;
      _error = null;
      _result = null;
    });
    try {
      await widget.service.forget();
      _address.clear();
      _token.clear();
    } catch (_) {
      _error = 'No pude quitarlo. Intentá de nuevo.';
    }
    await _load();
  }

  Widget _notices(ThemeData theme) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text('Avisos', style: theme.textTheme.titleMedium),
            const SizedBox(height: 6),
            const Text('Cuando un agente termina o falla te llega un aviso, '
                'también con la app cerrada. Se activan una vez en Settings › '
                'Push Notifications.'),
            const SizedBox(height: 8),
            OutlinedButton(
              key: const Key('forja-test-notice'),
              onPressed: _testing ? null : _testNotice,
              child: Text(_testing ? 'Enviando…' : 'Probar un aviso'),
            ),
            if (_notice case final notice?) ...[
              const SizedBox(height: 8),
              Text(
                  notice.isEmpty
                      ? 'Enviado. Tendría que aparecer en unos segundos.'
                      : notice,
                  key: const Key('forja-notice-result')),
            ],
          ]),
        ),
      );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(title: const Text('Forja')),
      body: SafeArea(
        child: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            if (_busy) const LinearProgressIndicator(),
            const Text('Tus proyectos web y los agentes que trabajan en ellos. '
                'Se llega por tu red privada: Tailscale tiene que estar '
                'conectado en este dispositivo.'),
            const SizedBox(height: 16),
            TextField(
              key: const Key('forja-address'),
              controller: _address,
              keyboardType: TextInputType.url,
              autocorrect: false,
              enableSuggestions: false,
              decoration: const InputDecoration(
                  labelText: 'Dirección de Forja',
                  hintText: 'https://forja.tu-red.ts.net'),
            ),
            const SizedBox(height: 12),
            TextField(
              key: const Key('forja-token'),
              controller: _token,
              obscureText: true,
              autocorrect: false,
              enableSuggestions: false,
              decoration: InputDecoration(
                  labelText: 'Token',
                  hintText: _hasToken ? 'Guardado en el dispositivo' : null,
                  helperText: 'Lo creás en la web de Forja: Ajustes › Acceso '
                      'para otras apps, con permiso para hacer cambios.',
                  helperMaxLines: 3),
            ),
            const SizedBox(height: 16),
            FilledButton(
              key: const Key('forja-save'),
              onPressed: _busy ? null : _save,
              child: const Text('Guardar y probar'),
            ),
            if (_saved != null)
              TextButton(
                key: const Key('forja-forget'),
                onPressed: _busy ? null : _forget,
                child: const Text('Quitar de este dispositivo'),
              ),
            const SizedBox(height: 8),
            if (_error != null) ForjaErrorCard(_error!),
            if (_failure case final failure?) ForjaFailureCard(failure),
            if (_result != null)
              Card(
                key: const Key('forja-result'),
                child: Padding(
                    padding: const EdgeInsets.all(16), child: Text(_result!)),
              ),
            if (_hasToken) _notices(theme),
            const SizedBox(height: 8),
            Text(
                'El token queda en el llavero de este dispositivo y solo se '
                'manda a esa dirección.',
                style: theme.textTheme.bodySmall
                    ?.copyWith(color: theme.colorScheme.onSurfaceVariant)),
          ],
        ),
      ),
    );
  }
}
