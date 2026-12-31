import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:wayland_native_view/wayland_native_view.dart';
import 'package:webkit_webview/webkit_webview_platform_interface.dart';

import 'view.dart';

/// A webview shown inside the Flutter UI by [WebkitWaylandView].
///
/// The page runs in a `webkit_webview_host` process whose GTK window is a client of a nested
/// Wayland compositor ([viewController]); the compositor's output is a Flutter texture, so Flutter
/// widgets can be drawn over the page and the page follows the widget's size and position.
///
/// Every [WebkitWebview] method is available. Closing the webview, by [close], [dispose] or the page
/// (`window.close()`), also disposes [viewController].
class WebkitWaylandController implements WebkitEmbeddedWebview {
  WebkitWaylandController._(this.viewController, this._webview) {
    viewController.toplevel.addListener(_updateFullscreen);
    unawaited(_webview.onClose.then((_) => _release()));
  }

  /// Starts a nested compositor and a webview on it.
  ///
  /// [configuration] is that of [WebkitWindow.create]; the window size only applies until the
  /// view is laid out, and [WebkitConfiguration.headless] is ignored. [keyboard], [background],
  /// [shareClipboard] and [enableDmabuf] configure the compositor (see
  /// [WaylandNativeViewController.create]). [environment] adds variables to the host process's
  /// environment, which is otherwise [WaylandNativeViewController.clientEnvironment].
  static Future<WebkitWaylandController> create({
    WebkitConfiguration configuration = const WebkitConfiguration(),
    WaylandKeyboardConfig keyboard = const WaylandKeyboardConfig(),
    Color background = const Color(0x00000000),
    bool shareClipboard = true,
    bool enableDmabuf = true,
    Map<String, String>? environment,
  }) async {
    final view = await WaylandNativeViewController.create(
      keyboard: keyboard,
      background: background,
      shareClipboard: shareClipboard,
      enableDmabuf: enableDmabuf,
    );
    final WebkitWebview webview;
    try {
      webview = await WebkitWebviewPlatform.instance.createHosted(
        configuration,
        environment: view.clientEnvironment(environment),
      );
    } catch (_) {
      await view.dispose();
      rethrow;
    }
    return WebkitWaylandController._(view, webview);
  }

  /// The nested compositor showing the page: its input switch, toplevel state and events.
  final WaylandNativeViewController viewController;

  final WebkitWebview _webview;
  final ValueNotifier<bool> _fullscreen = ValueNotifier<bool>(false);
  bool _released = false;

  void _updateFullscreen() {
    _fullscreen.value = viewController.toplevel.value?.fullscreen ?? false;
  }

  Future<void> _release() async {
    if (_released) return;
    _released = true;
    viewController.toplevel.removeListener(_updateFullscreen);
    _fullscreen.value = false;
    await viewController.dispose();
  }

  /// Closes the webview, waits up to [timeout] for its process to finish, and disposes
  /// [viewController].
  Future<void> dispose({Duration timeout = const Duration(seconds: 5)}) async {
    close();
    await onClose.timeout(timeout, onTimeout: () {});
    await _release();
  }

  @override
  ValueListenable<bool> get isFullscreen => _fullscreen;

  @override
  Widget buildView(BuildContext context) => WebkitWaylandView(controller: this);

  // WebkitWebview.

  @override
  Future<void> get onClose => _webview.onClose;

  @override
  ValueListenable<bool> get isNavigating => _webview.isNavigating;

  @override
  ValueListenable<String?> get url => _webview.url;

  @override
  ValueListenable<String> get title => _webview.title;

  @override
  ValueListenable<double> get progress => _webview.progress;

  @override
  void launch(String url) => _webview.launch(url);

  @override
  void loadHtml(String html, {String? baseUrl}) => _webview.loadHtml(html, baseUrl: baseUrl);

  @override
  void addScriptToExecuteOnDocumentCreated(String javaScript) =>
      _webview.addScriptToExecuteOnDocumentCreated(javaScript);

  @override
  Future<void> setApplicationNameForUserAgent(String applicationName) =>
      _webview.setApplicationNameForUserAgent(applicationName);

  @override
  Future<void> setUserAgent(String? userAgent) => _webview.setUserAgent(userAgent);

  @override
  Future<void> back() => _webview.back();

  @override
  Future<void> forward() => _webview.forward();

  @override
  Future<void> reload() => _webview.reload();

  @override
  Future<void> stop() => _webview.stop();

  @override
  void setOnHistoryChangedCallback(WebkitHistoryChangedCallback? callback) =>
      _webview.setOnHistoryChangedCallback(callback);

  @override
  void setOnUrlRequestCallback(WebkitUrlRequestCallback? callback) =>
      _webview.setOnUrlRequestCallback(callback);

  @override
  void setOnNavigationRequestCallback(WebkitNavigationRequestCallback? callback) =>
      _webview.setOnNavigationRequestCallback(callback);

  @override
  void addOnWebMessageReceivedCallback(WebkitMessageCallback callback) =>
      _webview.addOnWebMessageReceivedCallback(callback);

  @override
  void removeOnWebMessageReceivedCallback(WebkitMessageCallback callback) =>
      _webview.removeOnWebMessageReceivedCallback(callback);

  @override
  void setOnWebProcessTerminatedCallback(WebkitProcessTerminatedCallback? callback) =>
      _webview.setOnWebProcessTerminatedCallback(callback);

  @override
  void close() => _webview.close();

  @override
  Future<String?> evaluateJavaScript(String javaScript) => _webview.evaluateJavaScript(javaScript);

  @override
  Future<List<WebkitCookie>> getAllCookies() => _webview.getAllCookies();

  @override
  Future<void> clearCookies() => _webview.clearCookies();

  @override
  Future<void> clearWebsiteData() => _webview.clearWebsiteData();
}
