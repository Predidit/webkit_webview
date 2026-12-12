import 'package:webkit_webview/webkit_webview_platform_interface.dart';

import 'controller.dart';

/// Makes `WebkitWindow.createEmbedded` and `WebkitView` of package:webkit_webview create and
/// show [WebkitWaylandController]s.
///
/// Flutter registers it when the application starts, because this package is a Dart plugin:
/// depending on it is enough.
class WebkitWaylandEmbedder extends WebkitEmbedder {
  /// Called by Flutter's generated plugin registrant.
  static void registerWith() {
    WebkitEmbedder.instance = WebkitWaylandEmbedder();
  }

  @override
  Future<WebkitEmbeddedWebview> create(WebkitConfiguration configuration) {
    return WebkitWaylandController.create(configuration: configuration);
  }
}
