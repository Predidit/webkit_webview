import 'dart:async';

import 'package:flutter/foundation.dart';

import 'cookie.dart';

typedef WebkitHistoryChangedCallback = void Function(bool canGoBack, bool canGoForward);

/// Callback when the webview starts to load [url].
///
/// The returned value is not used: the navigation always proceeds.
typedef WebkitUrlRequestCallback = bool Function(String url);

/// A navigation request reported before WebKit commits it.
class WebkitNavigationRequest {
  const WebkitNavigationRequest({
    required this.url,
    required this.isUserGesture,
    required this.isNewWindow,
  });

  /// The target URL of the navigation request.
  final String url;

  /// Whether the navigation was triggered by a user gesture.
  final bool isUserGesture;

  /// Whether the page asked for a new window: a `target="_blank"` link or `window.open()`. It is
  /// opened in this view instead.
  final bool isNewWindow;
}

/// Decides whether a [WebkitNavigationRequest] should proceed.
///
/// Return `true` to allow the navigation or `false` to cancel it.
typedef WebkitNavigationRequestCallback = FutureOr<bool> Function(WebkitNavigationRequest request);

/// Callback when the page posts a message (see [WebkitWebview.addOnWebMessageReceivedCallback]).
typedef WebkitMessageCallback = void Function(String message);

/// Why the web process behind a webview went away.
enum WebkitProcessTerminationReason {
  /// The web process crashed.
  crashed,

  /// The web process used more memory than WebKit allows.
  exceededMemoryLimit,

  /// Any other reason reported by WebKit.
  other,
}

/// Callback when the web process of the webview terminates.
///
/// The page is gone and no further navigation or web message events will arrive for it. Treat
/// this as a failure of whatever was waiting on the page.
typedef WebkitProcessTerminatedCallback = void Function(WebkitProcessTerminationReason reason);

abstract class WebkitWebview {
  /// Completes when the webview has been closed, either by [close] or by the user.
  Future<void> get onClose;

  /// Whether the webview is currently loading a page.
  ValueListenable<bool> get isNavigating;

  /// The URL of the page, or of the navigation in progress; `null` if there is neither.
  ValueListenable<String?> get url;

  /// The current page title, or an empty string when unavailable.
  ValueListenable<String> get title;

  /// The estimated load progress of the current page, from `0.0` to `1.0`.
  ValueListenable<double> get progress;

  /// Navigates to the given URL.
  void launch(String url);

  /// Loads [html] as the page content.
  /// When [baseUrl] is given, relative URLs in [html] resolve against it.
  void loadHtml(String html, {String? baseUrl});

  /// Adds a script that runs in the top frame of every page, before the page starts to load.
  void addScriptToExecuteOnDocumentCreated(String javaScript);

  /// Replaces the webview's user agent. Pass `null` or an empty string to restore WebKit's default.
  Future<void> setUserAgent(String? userAgent);

  /// Navigates to the previous page in the history.
  Future<void> back();

  /// Navigates to the next page in the history.
  Future<void> forward();

  /// Reloads the current page.
  Future<void> reload();

  /// Stops all navigations and pending resource fetches.
  Future<void> stop();

  /// Registers a callback that is invoked when the webview history changes.
  void setOnHistoryChangedCallback(WebkitHistoryChangedCallback? callback);

  void setOnUrlRequestCallback(WebkitUrlRequestCallback? callback);

  /// Registers a callback that can asynchronously allow (`true`) or cancel (`false`) navigations
  /// before WebKit commits them.
  ///
  /// Called for every navigation of the page and its frames, also those started by [launch] and
  /// [loadHtml] (whose URL is the base URL, or `about:blank`), after [setOnUrlRequestCallback]'s
  /// callback. New windows opened without user interaction are dropped without asking.
  ///
  /// The navigation waits for the answer; another navigation or [stop] makes it void. If the
  /// callback throws, the navigation is cancelled.
  void setOnNavigationRequestCallback(WebkitNavigationRequestCallback? callback);

  /// Registers a callback for messages posted by the page through
  /// `window.webkit.messageHandlers.msgToNative.postMessage(message)`. Only strings are delivered.
  void addOnWebMessageReceivedCallback(WebkitMessageCallback callback);

  void removeOnWebMessageReceivedCallback(WebkitMessageCallback callback);

  /// Registers a callback that is invoked when the web process of the webview terminates.
  /// [isNavigating] is reset to false before it runs.
  void setOnWebProcessTerminatedCallback(WebkitProcessTerminatedCallback? callback);

  /// Closes the webview and its window.
  void close();

  /// Evaluates JavaScript in the webview and returns the result encoded as JSON.
  Future<String?> evaluateJavaScript(String javaScript);

  /// Returns the cookies that apply to the current page.
  Future<List<WebkitCookie>> getAllCookies();

  /// Clears cookies for this webview's web context without closing it.
  ///
  /// Non-incognito webviews in the same process share one context.
  Future<void> clearCookies();

  /// Clears all cookies and website data for this webview's web context without closing it.
  ///
  /// Non-incognito webviews in the same process share one context.
  Future<void> clearWebsiteData();
}
