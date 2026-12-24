// A web view without a platform: records what is loaded and lets a test play
// the part of the browser.

import 'package:flutter/widgets.dart';
import 'package:webview_flutter_platform_interface/webview_flutter_platform_interface.dart';

class FakeWebViewPlatform extends WebViewPlatform {
  FakeWebViewController? controller;
  FakeNavigationDelegate? delegate;

  @override
  PlatformWebViewController createPlatformWebViewController(
          PlatformWebViewControllerCreationParams params) =>
      controller = FakeWebViewController(params);

  @override
  PlatformNavigationDelegate createPlatformNavigationDelegate(
          PlatformNavigationDelegateCreationParams params) =>
      delegate = FakeNavigationDelegate(params);

  @override
  PlatformWebViewWidget createPlatformWebViewWidget(
          PlatformWebViewWidgetCreationParams params) =>
      _FakeWebViewWidget(params);
}

class FakeWebViewController extends PlatformWebViewController {
  FakeWebViewController(super.params) : super.implementation();

  final loaded = <LoadRequestParams>[];
  int reloads = 0;

  @override
  Future<void> loadRequest(LoadRequestParams params) async =>
      loaded.add(params);
  @override
  Future<void> reload() async => reloads++;
  @override
  Future<bool> canGoBack() async => false;
  @override
  Future<void> setJavaScriptMode(JavaScriptMode javaScriptMode) async {}
  @override
  Future<void> setPlatformNavigationDelegate(
      PlatformNavigationDelegate handler) async {}
}

class FakeNavigationDelegate extends PlatformNavigationDelegate {
  FakeNavigationDelegate(super.params) : super.implementation();

  late NavigationRequestCallback onRequest;
  late ProgressCallback onProgress;
  late WebResourceErrorCallback onError;

  @override
  Future<void> setOnNavigationRequest(
          NavigationRequestCallback onNavigationRequest) async =>
      onRequest = onNavigationRequest;
  @override
  Future<void> setOnProgress(ProgressCallback onProgress) async =>
      this.onProgress = onProgress;
  @override
  Future<void> setOnWebResourceError(
          WebResourceErrorCallback onWebResourceError) async =>
      onError = onWebResourceError;
}

class _FakeWebViewWidget extends PlatformWebViewWidget {
  _FakeWebViewWidget(super.params) : super.implementation();

  @override
  Widget build(BuildContext context) =>
      const SizedBox.expand(key: Key('web-view'));
}
