# webkit_webview

WebKitGTK webviews for Flutter on Linux:

- **In a window of its own**, beside the Flutter window.
- **Headless**: no window on screen, yet the page behaves as if it were shown. Media autoplays,
  `requestAnimationFrame` and `IntersectionObserver` run, timers are not throttled, so players that
  only load their streams once on screen do so, and user scripts can capture what they load.
- **Embedded in the Flutter UI**, with Flutter widgets drawn over the page: add
  [webkit_webview_wayland_view](https://pub.dev/packages/webkit_webview_wayland_view).

This package works on its own; it does not depend on Wayland and runs under X11 too.

Every public name starts with `Webkit`, so the package can be imported next to other webview
plugins (for the other platforms of an application) without `hide` or prefixes.

## Requirements

WebKitGTK and GTK 3 development files. The plugin links webkit2gtk-4.1 (libsoup 3), or
webkit2gtk-4.0 when 4.1 is missing.

| Distribution  | Packages                               |
| ------------- | -------------------------------------- |
| Debian/Ubuntu | `libgtk-3-dev libwebkit2gtk-4.1-dev`   |
| Fedora        | `gtk3-devel webkit2gtk4.1-devel`       |
| Arch/Manjaro  | `gtk3 webkit2gtk-4.1`                  |

Media plays through GStreamer. Most sites need gst-plugins-good (WebM, VP8/VP9), gst-plugins-bad
and gst-libav (H.264 and AAC, which HLS and most MP4 streams use). Users of your application need
the runtime libraries of the same packages.

## Usage

```dart
import 'package:webkit_webview/webkit_webview.dart';

final webview = await WebkitWindow.create(
  configuration: const WebkitConfiguration(title: 'Docs', windowWidth: 1024, windowHeight: 768),
);
webview
  ..setOnUrlRequestCallback((String url) => !url.startsWith('https://ads.'))
  ..addOnWebMessageReceivedCallback((String message) => print(message))
  ..launch('https://docs.flutter.dev');

final title = await webview.evaluateJavaScript('document.title'); // JSON: '"Flutter docs"'
await webview.onClose; // The user closed the window, or webview.close() was called.
```

Pages send messages with `window.webkit.messageHandlers.msgToNative.postMessage('text')`.

### API

| API                                   | What it does                                                 |
| ------------------------------------- | ------------------------------------------------------------ |
| `WebkitWindow.create`                 | Creates a webview in a window, or headless. `WebkitConfiguration`: window size and title, `userScripts`, `headless`, `proxy`, `autoplayPolicy`, `muted`, `userAgent`, `incognito` |
| `WebkitWindow.createEmbedded`         | Creates a webview shown by the `WebkitView` widget (needs an embedding package) |
| `WebkitWindow.clearAll`               | Closes every webview, then clears cookies and website data   |
| `WebkitWindow.clearCookies` / `clearWebsiteData` | Clears cookies or all website data of the default context without closing webviews |
| `WebkitWebview`                       | `launch`, `loadHtml`, `back`, `forward`, `reload`, `stop`, `close`, `onClose`, `isNavigating`, `url`, `title`, `progress`, `evaluateJavaScript`, `getAllCookies`, `clearCookies`, `clearWebsiteData`, `setUserAgent`, `addScriptToExecuteOnDocumentCreated`, and callbacks for history changes, URL requests, async navigation interception, page messages and web process termination |
| `WebkitUserScript`                    | A script injected at document start or end, in every frame or the main one |
| `WebkitCookie`                        | A cookie returned by `getAllCookies`                         |

### Migrating from desktop_webview_window

The methods and their behaviour are those of desktop_webview_window's Linux implementation; only
the type names differ:

`setApplicationNameForUserAgent` is gone: `setUserAgent` replaces the whole user agent instead.

| desktop_webview_window          | webkit_webview                    |
| ------------------------------- | --------------------------------- |
| `WebviewWindow`                 | `WebkitWindow`                    |
| `Webview`                       | `WebkitWebview`                   |
| `CreateConfiguration`           | `WebkitConfiguration`             |
| `ProxyConfiguration`            | `WebkitProxy`                     |
| `UserScript`                    | `WebkitUserScript`                |
| `UserScriptInjectionTime`       | `WebkitUserScriptInjectionTime`   |
| `WebviewCookie`                 | `WebkitCookie`                    |
| `WebProcessTerminationReason`   | `WebkitProcessTerminationReason`  |
| `OnHistoryChangedCallback`, `OnUrlRequestCallback`, `OnWebMessageReceivedCallback`, `OnWebProcessTerminatedCallback` | `WebkitHistoryChangedCallback`, `WebkitUrlRequestCallback`, `WebkitMessageCallback`, `WebkitProcessTerminatedCallback` |

## Headless webviews

```dart
final webview = await WebkitWindow.create(
  configuration: const WebkitConfiguration(
    headless: true,
    windowWidth: 1280, // Pages are laid out at this size.
    windowHeight: 720,
    userScripts: <WebkitUserScript>[
      WebkitUserScript(
        source: hookScript,
        injectionTime: WebkitUserScriptInjectionTime.documentStart,
      ),
    ],
  ),
);
webview
  ..addOnWebMessageReceivedCallback(onMessage)
  ..launch(pageUrl);
// ... once the page has given you what you need:
webview.close();
```

What a headless page sees:

- `document.visibilityState` is `visible`, and frames are produced, so `requestAnimationFrame`
  callbacks run and `IntersectionObserver` reports elements in the viewport. A page that keeps
  changing gets up to about 30 frames a second, and fewer where painting them is slow.
- Timers run at full rate.
- Media starts by itself: headless webviews default to `WebkitAutoplayPolicy.allow` and need no
  user gesture, with sound or not. They are muted by default (`muted: true`), so nothing is heard;
  set `muted: false` to hear them.
- `<video>` elements that are never painted still play. The plugin sets
  `WEBKIT_GST_ALLOW_PLAYBACK_OF_INVISIBLE_VIDEOS=1` when it registers, unless the variable is
  already set.

How: the webview's GTK window is realized but never shown, and the plugin maps the webview and
draws it into a 1×1 surface on every frame, so WebKit treats the page as visible. Each headless
webview therefore renders continuously: close it when you are done with it.

The example's [capture_scripts.dart](example/lib/capture_scripts.dart) has user scripts that report
the playlists a page reads by `fetch` or `XMLHttpRequest`, the sources of its `<video>` elements
(also those added later and those in iframes) and its iframes, in the style of video scrapers.

## Embedded webviews

Add [webkit_webview_wayland_view](https://pub.dev/packages/webkit_webview_wayland_view) to your
application's dependencies; nothing needs registering. Then:

```dart
final webview = await WebkitWindow.createEmbedded();
webview.launch('https://flutter.dev');
// In a build method; the page takes the widget's size:
WebkitView(webview: webview);
```

`WebkitWindow.isEmbeddingAvailable` tells whether an embedding package is present.

## Things to know

- Non-incognito webviews of the application's process share one WebKit context: cookies, cache and
  storage, the proxy (`WebkitConfiguration.proxy` applies to all of them) and `clearAll`. Cookies
  are kept in memory and are lost when the application exits. Other website data is stored in
  WebKit's default directories, named after the program name.
- Each `incognito: true` webview uses its own ephemeral WebKit context: cookies, cache, storage,
  and proxy stay in memory and are isolated from both normal and other incognito webviews.
- Embedded webviews each run in a `webkit_webview_host` process of their own (bundled into your
  application's `lib` directory), so their cookies and proxy are their own. They use the same
  program name, and so the same storage directories, as the application.
- `evaluateJavaScript` returns the result as JSON (`null` for `undefined`), and fails with a
  `PlatformException` when the script throws.

## Example and tests

```sh
cd example
flutter run -d linux
flutter test integration_test -d linux   # needs a desktop session (Wayland or X11)
```

The example opens pages in windows and captures media from headless pages (any URL, or a local test
site). The integration tests check headless rendering, autoplay and capture, the autoplay policy,
navigation, events, scripts, cookies, the user agent, history and `clearAll`.

## License

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE).
