import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:plugin_platform_interface/plugin_platform_interface.dart';

import 'create_configuration.dart';
import 'webview.dart';
import 'webview_impl.dart';

/// The platform side of webkit_webview.
///
/// [MethodChannelWebkitWebview] talks to the plugin's native code. Tests may replace [instance]
/// with a fake that extends this class.
abstract class WebkitWebviewPlatform extends PlatformInterface {
  WebkitWebviewPlatform() : super(token: _token);

  static final Object _token = Object();

  static WebkitWebviewPlatform _instance = MethodChannelWebkitWebview();

  static WebkitWebviewPlatform get instance => _instance;

  static set instance(WebkitWebviewPlatform instance) {
    PlatformInterface.verifyToken(instance, _token);
    _instance = instance;
  }

  /// Creates a webview in this process: in a window of its own, or headless.
  Future<WebkitWebview> create(WebkitConfiguration configuration);

  /// Creates a webview in a helper process (`webkit_webview_host`) started with exactly
  /// [environment], instead of in this process.
  ///
  /// Embedders use it to put the webview's window on another display, such as a nested Wayland
  /// compositor whose output the Flutter UI shows: GTK and WebKit cannot use two displays in one
  /// process. The window is shown undecorated and [WebkitConfiguration.headless] is ignored.
  /// [WebkitConfiguration.proxy] applies to that process only.
  Future<WebkitWebview> createHosted(
    WebkitConfiguration configuration, {
    required Map<String, String> environment,
  });

  /// Closes every webview, then clears all cookies and website data.
  Future<void> clearAll();

  /// Clears cookies from the application process's default web context without closing webviews.
  Future<void> clearCookies();

  /// Clears all cookies and website data from the application process's default web context
  /// without closing webviews.
  Future<void> clearWebsiteData();
}

/// The default [WebkitWebviewPlatform], backed by the `webkit_webview` method channel.
class MethodChannelWebkitWebview extends WebkitWebviewPlatform {
  @visibleForTesting
  final MethodChannel channel = const MethodChannel('webkit_webview');

  /// The open webviews, by view id.
  final Map<int, WebkitWebviewImpl> _webviews = <int, WebkitWebviewImpl>{};

  bool _handlerInstalled = false;

  void _installHandler() {
    if (_handlerInstalled) return;
    _handlerInstalled = true;
    channel.setMethodCallHandler((MethodCall call) async {
      try {
        _handleEvent(call);
      } catch (error, stack) {
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: error,
            stack: stack,
            library: 'webkit_webview',
            context: ErrorDescription('while handling ${call.method} ${call.arguments}'),
          ),
        );
      }
    });
  }

  Future<WebkitWebview> _create(Map<String, Object?> arguments) async {
    _installHandler();
    final viewId = await channel.invokeMethod<int>('create', arguments);
    if (viewId == null) {
      throw StateError('webkit_webview: create returned no view id');
    }
    final webview = WebkitWebviewImpl(viewId, channel);
    _webviews[viewId] = webview;
    return webview;
  }

  @override
  Future<WebkitWebview> create(WebkitConfiguration configuration) => _create(configuration.toMap());

  @override
  Future<WebkitWebview> createHosted(
    WebkitConfiguration configuration, {
    required Map<String, String> environment,
  }) {
    return _create(<String, Object?>{...configuration.toMap(), 'hostEnvironment': environment});
  }

  @override
  Future<void> clearAll() => channel.invokeMethod<void>('clearAll');

  @override
  Future<void> clearCookies() => channel.invokeMethod<void>('clearCookies');

  @override
  Future<void> clearWebsiteData() => channel.invokeMethod<void>('clearWebsiteData');

  void _handleEvent(MethodCall call) {
    final args = call.arguments as Map<Object?, Object?>;
    final webview = _webviews[args['id']! as int];
    // Events may still arrive for a webview that has just been closed.
    if (webview == null) return;
    switch (call.method) {
      case 'onWindowClose':
        _webviews.remove(webview.viewId);
        webview.onClosed();
      case 'onHistoryChanged':
        webview.onHistoryChanged(args['canGoBack']! as bool, args['canGoForward']! as bool);
      case 'onNavigationStarted':
        webview.onNavigationStarted();
      case 'onNavigationCompleted':
        webview.onNavigationCompleted();
      case 'onUrlChanged':
        webview.onUrlChanged(args['url']! as String);
      case 'onTitleChanged':
        webview.onTitleChanged(args['title']! as String);
      case 'onProgressChanged':
        webview.onProgressChanged((args['progress']! as num).toDouble());
      case 'onUrlRequested':
        webview.onUrlRequested(args['url']! as String);
      case 'onNavigationRequest':
        webview.onNavigationRequest(
          args['requestId']! as int,
          WebkitNavigationRequest(
            url: args['url']! as String,
            isUserGesture: args['isUserGesture'] as bool? ?? false,
            isNewWindow: args['isNewWindow'] as bool? ?? false,
          ),
        );
      case 'onJavascriptWebMessageReceived':
        webview.onWebMessageReceived(args['message']! as String);
      case 'onWebProcessTerminated':
        webview.onWebProcessTerminated(switch (args['reason']) {
          'crashed' => WebkitProcessTerminationReason.crashed,
          'exceededMemoryLimit' => WebkitProcessTerminationReason.exceededMemoryLimit,
          _ => WebkitProcessTerminationReason.other,
        });
    }
  }
}

/// Shows webviews inside the Flutter UI.
///
/// An embedding package, such as `webkit_webview_wayland_view`, sets [instance] when the
/// application starts (it registers itself as a Dart plugin), which enables
/// `WebkitWindow.createEmbedded` and `WebkitView`.
abstract class WebkitEmbedder {
  /// The registered embedder, if any.
  static WebkitEmbedder? instance;

  /// Creates a webview that [WebkitEmbeddedWebview.buildView] shows.
  ///
  /// [WebkitConfiguration.windowWidth] and [WebkitConfiguration.windowHeight] are only the size
  /// the page has until the view is laid out; it then follows the view.
  Future<WebkitEmbeddedWebview> create(WebkitConfiguration configuration);
}

/// A webview shown inside the Flutter UI.
abstract class WebkitEmbeddedWebview implements WebkitWebview {
  /// The widget showing the page. Build it in one place at a time.
  Widget buildView(BuildContext context);

  /// Whether the page is in fullscreen (for example a video player's fullscreen button). The view
  /// keeps its size: enlarge it if the page should fill the screen.
  ValueListenable<bool> get isFullscreen;
}
