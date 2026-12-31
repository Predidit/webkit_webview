/// WebKitGTK webviews for Flutter on Linux: in a window of their own, headless, or (with
/// `webkit_webview_wayland_view`) embedded in the Flutter UI.
library;

import 'package:flutter/widgets.dart';

import 'src/create_configuration.dart';
import 'src/platform_interface.dart';
import 'src/webview.dart';

export 'src/cookie.dart';
export 'src/create_configuration.dart';
export 'src/platform_interface.dart' show WebkitEmbeddedWebview;
export 'src/user_script.dart';
export 'src/user_script_injection_time.dart';
export 'src/webview.dart';

class WebkitWindow {
  WebkitWindow._();

  /// Whether a webview can be created on this device.
  ///
  /// WebKitGTK is linked into the plugin, so this is always true.
  static Future<bool> isWebviewAvailable() async => true;

  /// Creates a webview in a window of its own, or a headless one
  /// ([WebkitConfiguration.headless]).
  static Future<WebkitWebview> create({
    WebkitConfiguration configuration = const WebkitConfiguration(),
  }) {
    return WebkitWebviewPlatform.instance.create(configuration);
  }

  /// Whether [createEmbedded] is available: an embedding package such as
  /// `webkit_webview_wayland_view` is a dependency of the application.
  static bool get isEmbeddingAvailable => WebkitEmbedder.instance != null;

  /// Creates a webview shown inside the Flutter UI by [WebkitView].
  ///
  /// Throws an [UnsupportedError] unless [isEmbeddingAvailable].
  static Future<WebkitEmbeddedWebview> createEmbedded({
    WebkitConfiguration configuration = const WebkitConfiguration(),
  }) {
    final embedder = WebkitEmbedder.instance;
    if (embedder == null) {
      throw UnsupportedError(
        'Embedded webviews need an embedding package: add webkit_webview_wayland_view to the '
        "application's dependencies.",
      );
    }
    return embedder.create(configuration);
  }

  /// Closes every webview, then clears all cookies and website data.
  static Future<void> clearAll() => WebkitWebviewPlatform.instance.clearAll();

  /// Clears cookies from the application process's default web context without closing webviews.
  ///
  /// For incognito or embedded webviews, call [WebkitWebview.clearCookies] on the instance.
  static Future<void> clearCookies() => WebkitWebviewPlatform.instance.clearCookies();

  /// Clears all cookies and website data from the application process's default web context
  /// without closing webviews.
  ///
  /// For incognito or embedded webviews, call [WebkitWebview.clearWebsiteData] on the instance.
  static Future<void> clearWebsiteData() => WebkitWebviewPlatform.instance.clearWebsiteData();
}

/// Shows a [WebkitEmbeddedWebview] (see [WebkitWindow.createEmbedded]).
class WebkitView extends StatelessWidget {
  const WebkitView({super.key, required this.webview});

  final WebkitEmbeddedWebview webview;

  @override
  Widget build(BuildContext context) => webview.buildView(context);
}
