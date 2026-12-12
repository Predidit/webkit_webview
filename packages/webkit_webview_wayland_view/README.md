# webkit_webview_wayland_view

Embeds [webkit_webview](https://pub.dev/packages/webkit_webview) webviews in the Flutter UI on Linux. The page is part of
the widget tree: it is laid out at its widget's size, clipped, transformed and overlaid by Flutter
widgets like any other widget.

Each webview's GTK window runs in a `webkit_webview_host` process (shipped by webkit_webview) as a
client of a nested Wayland compositor from
[wayland_native_view](https://pub.dev/packages/wayland_native_view), whose output is a Flutter
texture. The host session itself can be Wayland or X11.

## Usage

Add the package; it registers itself as webkit_webview's embedder when the application starts.

```yaml
dependencies:
  webkit_webview_wayland_view: ^0.1.0
```

With webkit_webview's API:

```dart
import 'package:webkit_webview/webkit_webview.dart';

final webview = await WebkitWindow.createEmbedded(
  configuration: const WebkitConfiguration(userScripts: <WebkitUserScript>[/* ... */]),
);
webview.launch('https://flutter.dev');

// In a build method:
Stack(
  children: <Widget>[
    Positioned.fill(child: WebkitView(webview: webview)),
    const Positioned(right: 16, bottom: 16, child: Card(child: Text('Over the page'))),
  ],
);

// When done; also closes the compositor. A page calling window.close() does the same.
webview.close();
```

Or with this package's controller, for the compositor's options and state:

```dart
import 'package:webkit_webview_wayland_view/webkit_webview_wayland_view.dart';

final controller = await WebkitWaylandController.create(
  configuration: const WebkitConfiguration(),
  shareClipboard: true, // Text copied in the page reaches the host clipboard, and back.
  environment: <String, String>{'LANGUAGE': 'en'}, // Added to the host process's environment.
);
controller.launch('https://flutter.dev');

WebkitWaylandView(
  controller: controller,
  keyFilter: (KeyEvent event) => event.logicalKey != LogicalKeyboardKey.f11, // F11 stays in Flutter.
);

controller.viewController.setInputPassthrough(false); // Let Flutter widgets have all input.
await controller.dispose();
```

`WebkitWaylandController` is a `WebkitWebview`: navigation, scripts, cookies, user agent, messages
and every callback work as for a window.

### Fullscreen

When the page enters fullscreen (a video player's button, `element.requestFullscreen()`), it is
granted at the widget's size and `webview.isFullscreen` becomes true. To give the page the whole
window, make its widget fill the window while `isFullscreen` is true, as the example does by hiding
its app bar.

## What works

- Pointer, scroll, touch and keyboard input, with xkb layouts; the page gets keyboard focus when
  clicked (see `WebkitWaylandView`'s switches and `keyFilter`).
- Input methods: the host process uses the session's fcitx or IBus through D-Bus. When the
  application's environment names none, the compositor picks the running one.
- Text clipboard in both directions, with `shareClipboard` (on by default).
- Cursors, popups (`<select>` menus, context menus) and tooltips, within the widget.
- Video and GPU-accelerated rendering, with frames passed as dmabufs when the GPU allows it.
- When the host process ends unexpectedly, the webview reports
  `WebkitProcessTerminationReason.crashed` and closes.

## Limitations

Those of [wayland_native_view](https://pub.dev/packages/wayland_native_view#limitations), notably:
drag and drop is cancelled, only text is shared with the clipboard, and input method candidate
windows may appear at the screen's edge rather than at the text cursor.

Each embedded webview is a process with its own WebKit context: cookies and the proxy are not
shared with other webviews (see webkit_webview's notes).

## Requirements

webkit_webview's requirements, plus those of
[wayland_native_view](https://pub.dev/packages/wayland_native_view#requirements): libwayland,
libxkbcommon, pixman, libepoxy and EGL development files, and Flutter's OpenGL renderer (the
default).

## Example and tests

```sh
cd example
flutter run -d linux
flutter test integration_test -d linux
```

The example is a small browser with a Flutter overlay on the page. The integration tests check
layout, clicks, typing, fullscreen, scripts, cookies, closing and a crashing host.

## License

Apache License 2.0; see [LICENSE](LICENSE).
