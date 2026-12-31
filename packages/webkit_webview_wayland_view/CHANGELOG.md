## 0.2.0

- **Breaking:** Requires webkit_webview 0.2.0. `setApplicationNameForUserAgent` is removed, as it is
  there; `setUserAgent` replaces the whole user agent.
- Embedded webviews support what webkit_webview 0.2.0 adds: `loadHtml`, `setUserAgent`,
  `setOnNavigationRequestCallback`, `url`, `title`, `progress`, `clearCookies`, `clearWebsiteData`
  and `WebkitConfiguration.incognito`.

## 0.1.0

- First release: webkit_webview webviews embedded in the Flutter UI through wayland_native_view,
  with `WebkitWaylandController` and `WebkitWaylandView`. Depending on the package makes
  `WebkitWindow.createEmbedded` and `WebkitView` use it.
