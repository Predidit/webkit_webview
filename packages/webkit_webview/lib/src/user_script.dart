import 'user_script_injection_time.dart';

/// A script injected into every page the webview loads.
class WebkitUserScript {
  const WebkitUserScript({
    required this.source,
    this.injectionTime = WebkitUserScriptInjectionTime.documentEnd,
    this.forAllFrames = true,
  });

  /// The script source code.
  final String source;

  /// The injection time.
  final WebkitUserScriptInjectionTime injectionTime;

  /// Whether the script is injected into all frames, or only the top one.
  final bool forAllFrames;

  Map<String, dynamic> toMap() {
    return <String, dynamic>{
      'source': source,
      'injectionTime': injectionTime.index,
      'forAllFrames': forAllFrames,
    };
  }
}
