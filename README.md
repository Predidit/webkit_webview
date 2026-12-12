# webkit_webview

WebKitGTK webviews for Flutter on Linux.

| Package                                                             | What it does                                                                                     |
| ------------------------------------------------------------------- | ------------------------------------------------------------------------------------------------ |
| [webkit_webview](packages/webkit_webview)                           | Webviews in a window of their own, or headless, with media autoplay and rendering as if shown. Works on its own, on Wayland or X11. |
| [webkit_webview_wayland_view](packages/webkit_webview_wayland_view) | Adds webviews embedded in the Flutter UI, drawn by a nested Wayland compositor ([wayland_native_view](https://github.com/Predidit/wayland_native_view)). |

Applications depend on webkit_webview, and add webkit_webview_wayland_view when they embed
webviews; both are used through webkit_webview's `WebkitWindow` API.

## Development

```sh
cd packages/webkit_webview && flutter test && (cd example && flutter test integration_test -d linux)
cd packages/webkit_webview_wayland_view && flutter test && (cd example && flutter test integration_test -d linux)
```

`pubspec_overrides.yaml` makes webkit_webview_wayland_view use the webkit_webview of this
repository.

## License

Apache License 2.0; see [LICENSE](LICENSE) and [NOTICE](NOTICE).
