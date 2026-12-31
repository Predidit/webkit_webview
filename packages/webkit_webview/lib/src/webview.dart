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

  /// Whether WebKit classifies the request as a new-window action (for example `target="_blank"`
  /// links or user-initiated `window.open()`).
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

  /// The current page URL, or `null` before any page loads.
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

  /// Appends a string to the webview's user agent.
  Future<void> setApplicationNameForUserAgent(String applicationName);

  /// Replaces the webview's user agent. Pass `null` or an empty string to restore WebKit's default.
  /// To keep WebKit's default and only append a suffix, use [setApplicationNameForUserAgent].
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
  /// Does not distinguish main-frame from subframe navigations. Cancelled non-`isNewWindow`
  /// requests still report [setOnUrlRequestCallback] first. For
  /// [WebkitNavigationRequest.isNewWindow], returning `true` loads the URL with GET (without
  /// opener, headers, or body) in this view once (including script popups; empty and `about:blank`
  /// are ignored). Navigation changes, main-frame commits, and web-process termination ignore any
  /// pending decisions; setting `null` only affects subsequent requests.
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
