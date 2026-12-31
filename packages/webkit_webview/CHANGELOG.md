## 0.2.0

- **Breaking:** `setApplicationNameForUserAgent` is removed. `setUserAgent` replaces the whole user
  agent, and `null` restores WebKit's default; `WebkitConfiguration.userAgent` sets it from the
  start.
- **Breaking:** `WebkitWebview` has new members, which classes that implement it have to add.
  Embedded webviews need webkit_webview_wayland_view 0.2.0.
- Add `loadHtml`, which shows an HTML string, with an optional base URL.
- Add `setOnNavigationRequestCallback`, which allows or cancels navigations asynchronously,
  including those to custom URL schemes.
- Add `url`, `title` and `progress`, which follow the state of the page.
- Add `WebkitConfiguration.incognito` for webviews that keep their cookies and website data in
  memory, apart from those of other webviews.
- Add `clearCookies` and `clearWebsiteData`, on `WebkitWindow` and on each webview, which clear the
  data without closing webviews.

## 0.1.2

- Headless webviews no longer hang on machines where painting them is slow. Once a paint took longer
  than the 16 ms frame interval, WebKit's messages were never handled: pages did not finish loading,
  and page messages and script results never arrived.
- Headless webviews are painted up to 30 times a second instead of 60, and less often where painting
  is slow, so that the application stays responsive. This is the `requestAnimationFrame` rate of
  pages that keep changing; timers, network and media are not affected.

## 0.1.1

- Headless webviews no longer stall on WebKitGTK before 2.54. Painting a view whose navigation
  had no main resource yet blocked the GTK thread for 500 ms per frame, so the first page never
  loaded and the application stopped responding. Such frames are now skipped.

## 0.1.0

- First release: WebKitGTK webviews (webkit2gtk-4.1, or 4.0) in a window of their own, and
  headless webviews that render, run timers and observers, and play media as if they were shown.
- `WebkitConfiguration.autoplayPolicy` and `WebkitConfiguration.muted`; headless webviews default
  to autoplay allowed and muted.
- `WebkitWindow.createEmbedded` and `WebkitView`, for embedding packages such as
  webkit_webview_wayland_view, and the `webkit_webview_host` process they run webviews in.
