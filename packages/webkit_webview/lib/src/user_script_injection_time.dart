/// When a [WebkitUserScript] runs.
///
/// [WebkitUserScript]: package:webkit_webview/webkit_webview.dart
enum WebkitUserScriptInjectionTime {
  /// Injects the script at the start of the document, before any of its own scripts.
  documentStart,

  /// Injects the script at the end of the document, once it is parsed.
  documentEnd,
}
