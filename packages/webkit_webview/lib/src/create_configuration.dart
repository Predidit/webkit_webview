import 'user_script.dart';

/// An HTTP proxy. It is applied to every non-incognito webview of the process; incognito and
/// embedded webviews each have their own context and proxy.
class WebkitProxy {
  const WebkitProxy({required this.host, required this.port});

  final String host;
  final int port;

  Map<String, dynamic> toMap() => <String, dynamic>{'host': host, 'port': port};
}

/// Whether pages may start playing media by themselves.
enum WebkitAutoplayPolicy {
  /// Any media may start playing without a user gesture, with sound.
  allow,

  /// Only muted media may start by itself (WebKit's default).
  allowWithoutSound,

  /// No media starts without a user gesture.
  deny,
}

class WebkitConfiguration {
  const WebkitConfiguration({
    this.windowWidth = 1280,
    this.windowHeight = 720,
    this.title = '',
    this.userScripts = const <WebkitUserScript>[],
    this.headless = false,
    this.proxy,
    this.autoplayPolicy,
    this.muted,
    this.userAgent,
    this.incognito = false,
  });

  /// The size of the window, and the size headless pages are laid out at.
  final int windowWidth;
  final int windowHeight;

  /// The title of the window.
  final String title;

  /// Scripts that are injected into every page loaded by the webview.
  final List<WebkitUserScript> userScripts;

  /// Whether to create the webview without a window on screen.
  ///
  /// A headless page behaves as if it were shown: it is visible to its scripts
  /// (`document.visibilityState`), renders frames, runs `requestAnimationFrame` and
  /// `IntersectionObserver` callbacks, does not throttle timers, and plays media. Players that only
  /// start once they are on screen therefore load their streams as in a browser.
  final bool headless;

  final WebkitProxy? proxy;

  /// Defaults to [WebkitAutoplayPolicy.allow] for headless webviews, where nobody can start playback
  /// by hand, and to WebKit's default ([WebkitAutoplayPolicy.allowWithoutSound]) otherwise.
  final WebkitAutoplayPolicy? autoplayPolicy;

  /// Whether the page's audio is muted. Defaults to [headless]: a headless page plays, but nothing
  /// is heard.
  final bool? muted;

  /// Replaces the webview's default user agent before the first page loads.
  final String? userAgent;

  /// Whether to give this webview its own isolated ephemeral web context whose cookies, cache,
  /// website data, and proxy are not shared with normal or other incognito webviews and are not
  /// persisted to disk.
  final bool incognito;

  /// The policy that applies, with its default resolved.
  WebkitAutoplayPolicy? get effectiveAutoplayPolicy =>
      autoplayPolicy ?? (headless ? WebkitAutoplayPolicy.allow : null);

  /// Whether the page is muted, with its default resolved.
  bool get effectiveMuted => muted ?? headless;

  Map<String, dynamic> toMap() => <String, dynamic>{
    'windowWidth': windowWidth,
    'windowHeight': windowHeight,
    'title': title,
    'userScripts': userScripts.map((WebkitUserScript e) => e.toMap()).toList(),
    'headless': headless,
    'proxy': proxy?.toMap(),
    'autoplayPolicy': effectiveAutoplayPolicy?.name,
    'muted': effectiveMuted,
    'userAgent': userAgent,
    'incognito': incognito,
  };
}
