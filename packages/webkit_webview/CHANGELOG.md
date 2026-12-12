## 0.1.0

- First release: WebKitGTK webviews (webkit2gtk-4.1, or 4.0) in a window of their own, and
  headless webviews that render, run timers and observers, and play media as if they were shown.
- `WebkitConfiguration.autoplayPolicy` and `WebkitConfiguration.muted`; headless webviews default
  to autoplay allowed and muted.
- `WebkitWindow.createEmbedded` and `WebkitView`, for embedding packages such as
  webkit_webview_wayland_view, and the `webkit_webview_host` process they run webviews in.
