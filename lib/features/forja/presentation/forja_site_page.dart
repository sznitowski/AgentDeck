import 'package:flutter/material.dart';
import 'package:webview_flutter/webview_flutter.dart';

import '../application/forja_service.dart';
import '../domain/forja_api.dart';
import '../domain/forja_models.dart';
import 'forja_settings_page.dart';
import 'forja_widgets.dart';

/// A project's site inside the app. It is turned on if it was off.
///
/// The web view gets an address that works once, never the token, and stays in
/// the site: a link to somewhere else is not followed.
class ForjaSitePage extends StatefulWidget {
  const ForjaSitePage(
      {super.key, required this.service, required this.projectId});

  final ForjaService service;
  final String projectId;

  @override
  State<ForjaSitePage> createState() => _ForjaSitePageState();
}

class _ForjaSitePageState extends State<ForjaSitePage> {
  var _target = ForjaTarget.preview;
  WebViewController? _web;
  ForjaFailure? _failure;

  /// Of the page being loaded, from 0 to 1.
  double _progress = 0;

  /// Changes with every opening, so late answers of another are ignored.
  int _run = 0;

  @override
  void initState() {
    super.initState();
    _open();
  }

  Future<void> _open() async {
    final run = ++_run;
    setState(() {
      _web = null;
      _failure = null;
      _progress = 0;
    });
    try {
      if (WebViewPlatform.instance == null) {
        throw const ForjaFailure(ForjaFailureKind.rejected,
            'Los sitios se ven dentro de la app solo en el iPhone.');
      }
      final api = await widget.service.api();
      final site = await api.startSite(widget.projectId, _target);
      if (!site.isRunning) {
        throw ForjaFailure(ForjaFailureKind.rejected,
            site.error ?? 'El sitio no arrancó. Probá de nuevo.');
      }
      final url = await api.siteView(widget.projectId, _target);
      if (!mounted || run != _run) return;
      final web = WebViewController();
      await web.setJavaScriptMode(JavaScriptMode.unrestricted);
      await web.setNavigationDelegate(NavigationDelegate(
        onNavigationRequest: (request) => _allow(url, request),
        onProgress: (value) {
          if (mounted && run == _run) setState(() => _progress = value / 100);
        },
        onWebResourceError: (error) {
          if (mounted && run == _run) _loadFailed(error);
        },
      ));
      await web.loadRequest(url);
      if (mounted && run == _run) setState(() => _web = web);
    } catch (error) {
      if (mounted && run == _run) {
        setState(() => _failure = forjaFailure(error));
      }
    }
  }

  NavigationDecision _allow(Uri site, NavigationRequest request) {
    final url = Uri.tryParse(request.url);
    // Frames, such as a map or a video, are part of the page.
    if (!request.isMainFrame ||
        request.url == 'about:blank' ||
        (url != null &&
            url.scheme == site.scheme &&
            url.host == site.host &&
            url.port == site.port)) {
      return NavigationDecision.navigate;
    }
    if (mounted) {
      final where = url == null || url.host.isEmpty ? 'otra app' : url.host;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
            content: Text('Ese enlace sale del sitio, a $where. Acá no se '
                'abre.')));
    }
    return NavigationDecision.prevent;
  }

  void _loadFailed(WebResourceError error) {
    // iOS reports a load that was replaced (-999) or not allowed (102) as an
    // error too.
    if (error.isForMainFrame == false ||
        error.errorCode == -999 ||
        error.errorCode == 102) {
      return;
    }
    setState(() {
      _web = null;
      _failure = const ForjaFailure(ForjaFailureKind.unreachable);
    });
  }

  Future<void> _back() async {
    final web = _web;
    if (web != null && await web.canGoBack()) await web.goBack();
  }

  Future<void> _stop() async {
    _run++;
    try {
      await (await widget.service.api()).stopSite(widget.projectId, _target);
      if (mounted) Navigator.of(context).pop();
    } catch (error) {
      if (mounted) setState(() => _failure = forjaFailure(error));
    }
  }

  void _show(ForjaTarget target) {
    _target = target;
    _open();
  }

  Future<void> _settings() async {
    await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => ForjaSettingsPage(service: widget.service)));
    if (mounted) await _open();
  }

  @override
  Widget build(BuildContext context) {
    final web = _web;
    final failure = _failure;
    final preview = _target == ForjaTarget.preview;
    return Scaffold(
      appBar: AppBar(
        title: Text(preview ? 'Vista previa' : 'Publicado'),
        actions: [
          IconButton(
            key: const Key('forja-site-back'),
            tooltip: 'Página anterior del sitio',
            onPressed: web == null ? null : _back,
            icon: const Icon(Icons.undo),
          ),
          IconButton(
            key: const Key('forja-site-reload'),
            tooltip: 'Recargar',
            onPressed: web?.reload,
            icon: const Icon(Icons.refresh),
          ),
          PopupMenuButton<VoidCallback>(
            key: const Key('forja-site-menu'),
            onSelected: (action) => action(),
            itemBuilder: (_) => [
              PopupMenuItem(
                  value: () =>
                      _show(preview ? ForjaTarget.live : ForjaTarget.preview),
                  child: Text(
                      preview ? 'Ver lo publicado' : 'Ver la vista previa')),
              PopupMenuItem(
                  value: _open, child: const Text('Volver a la portada')),
              if (preview)
                PopupMenuItem(
                    value: _stop, child: const Text('Apagar la vista previa')),
            ],
          ),
        ],
      ),
      body: SafeArea(
        child: switch ((failure, web)) {
          (final failure?, _) => ListView(
              padding: const EdgeInsets.all(20),
              children: [
                ForjaFailureCard(failure,
                    onRetry: _open, onSettings: _settings),
              ],
            ),
          (_, final web?) => Column(children: [
              if (_progress < 1)
                LinearProgressIndicator(
                    minHeight: 3, value: _progress > 0 ? _progress : null),
              Expanded(child: WebViewWidget(controller: web)),
            ]),
          _ => const Center(
              key: Key('forja-site-starting'),
              child: Column(mainAxisSize: MainAxisSize.min, children: [
                CircularProgressIndicator(),
                SizedBox(height: 16),
                Text('Preparando el sitio…'),
              ]),
            ),
        },
      ),
    );
  }
}
