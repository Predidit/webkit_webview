import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import 'cookie.dart';
import 'webview.dart';

/// A [WebkitWebview] driven through the plugin's method channel; one per native web view.
class WebkitWebviewImpl extends WebkitWebview {
  WebkitWebviewImpl(this.viewId, this._channel);

  final int viewId;

  final MethodChannel _channel;

  bool _closed = false;

  final Completer<void> _closeCompleter = Completer<void>();

  final ValueNotifier<bool> _isNavigating = ValueNotifier<bool>(false);

  final ValueNotifier<String?> _url = ValueNotifier<String?>(null);

  final ValueNotifier<String> _title = ValueNotifier<String>('');

  final ValueNotifier<double> _progress = ValueNotifier<double>(0.0);

  WebkitHistoryChangedCallback? _onHistoryChanged;

  WebkitUrlRequestCallback? _onUrlRequestCallback;

  WebkitNavigationRequestCallback? _onNavigationRequest;

  bool _navigationRequestEnabled = false;

  final Set<WebkitMessageCallback> _onWebMessageReceivedCallbacks = <WebkitMessageCallback>{};

  WebkitProcessTerminatedCallback? _onWebProcessTerminated;

  /// Whether the webview has been closed.
  bool get isClosed => _closed;

  // Events sent by the native side.

  void onClosed() {
    if (_closed) return;
    _closed = true;
    _isNavigating.value = false;
    _closeCompleter.complete();
  }

  void onHistoryChanged(bool canGoBack, bool canGoForward) {
    _onHistoryChanged?.call(canGoBack, canGoForward);
  }

  void onNavigationStarted() {
    _isNavigating.value = true;
  }

  void onNavigationCompleted() {
    _progress.value = 1.0;
    _isNavigating.value = false;
  }

  void onUrlChanged(String url) {
    _url.value = url;
  }

  void onTitleChanged(String title) {
    _title.value = title;
  }

  void onProgressChanged(double progress) {
    _progress.value = progress;
  }

  void onUrlRequested(String url) {
    _onUrlRequestCallback?.call(url);
  }

  void onNavigationRequest(int requestId, WebkitNavigationRequest request) {
    final callback = _onNavigationRequest;
    if (callback == null) {
      _completeNavigationRequest(requestId, useDefault: true);
      return;
    }
    unawaited(
      Future<bool>.sync(() => callback(request)).then(
        (bool allow) => _completeNavigationRequest(requestId, allow: allow),
        onError: (Object error, StackTrace stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              library: 'webkit_webview',
              context: ErrorDescription('while deciding navigation to ${request.url}'),
            ),
          );
          _completeNavigationRequest(requestId, allow: false);
        },
      ),
    );
  }

  void _completeNavigationRequest(int requestId, {bool allow = false, bool useDefault = false}) {
    if (_closed) return;
    _send('completeNavigationRequest', <String, Object?>{
      'requestId': requestId,
      if (useDefault) 'useDefault': true else 'allow': allow,
    });
  }

  void onWebMessageReceived(String message) {
    for (final callback in List<WebkitMessageCallback>.of(_onWebMessageReceivedCallbacks)) {
      callback(message);
    }
  }

  void onWebProcessTerminated(WebkitProcessTerminationReason reason) {
    // The load in progress, if any, will never finish.
    _isNavigating.value = false;
    _onWebProcessTerminated?.call(reason);
  }

  // WebkitWebview interface.

  @override
  Future<void> get onClose => _closeCompleter.future;

  @override
  ValueListenable<bool> get isNavigating => _isNavigating;

  @override
  ValueListenable<String?> get url => _url;

  @override
  ValueListenable<String> get title => _title;

  @override
  ValueListenable<double> get progress => _progress;

  Map<String, Object?> _args([Map<String, Object?>? args]) => <String, Object?>{
    'viewId': viewId,
    ...?args,
  };

  /// Fire-and-forget calls: once the webview is closed they have nothing left to act on, so
  /// failures are ignored then.
  void _send(String method, [Map<String, Object?>? args]) {
    _channel.invokeMethod<void>(method, _args(args)).catchError((Object error, StackTrace stack) {
      if (_closed) return;
      FlutterError.reportError(
        FlutterErrorDetails(exception: error, stack: stack, library: 'webkit_webview'),
      );
    });
  }

  @override
  void launch(String url) => _send('launch', <String, Object?>{'url': url});

  @override
  void loadHtml(String html, {String? baseUrl}) =>
      _send('loadHtml', <String, Object?>{'html': html, 'baseUrl': baseUrl});

  @override
  void addScriptToExecuteOnDocumentCreated(String javaScript) {
    assert(javaScript.trim().isNotEmpty);
    _send('addScriptToExecuteOnDocumentCreated', <String, Object?>{'javaScript': javaScript});
  }

  @override
  Future<void> setApplicationNameForUserAgent(String applicationName) {
    return _channel.invokeMethod<void>(
      'setApplicationNameForUserAgent',
      _args(<String, Object?>{'applicationName': applicationName}),
    );
  }

  @override
  Future<void> setUserAgent(String? userAgent) {
    return _channel.invokeMethod<void>(
      'setUserAgent',
      _args(<String, Object?>{'userAgent': userAgent}),
    );
  }

  @override
  Future<void> back() => _channel.invokeMethod<void>('back', _args());

  @override
  Future<void> forward() => _channel.invokeMethod<void>('forward', _args());

  @override
  Future<void> reload() => _channel.invokeMethod<void>('reload', _args());

  @override
  Future<void> stop() => _channel.invokeMethod<void>('stop', _args());

  @override
  void setOnHistoryChangedCallback(WebkitHistoryChangedCallback? callback) {
    _onHistoryChanged = callback;
  }

  @override
  void setOnUrlRequestCallback(WebkitUrlRequestCallback? callback) {
    _onUrlRequestCallback = callback;
  }

  @override
  void setOnNavigationRequestCallback(WebkitNavigationRequestCallback? callback) {
    _onNavigationRequest = callback;
    final enabled = callback != null;
    if (_closed || _navigationRequestEnabled == enabled) return;
    _navigationRequestEnabled = enabled;
    _send('setNavigationRequestEnabled', <String, Object?>{'enabled': enabled});
  }

  @override
  void addOnWebMessageReceivedCallback(WebkitMessageCallback callback) {
    _onWebMessageReceivedCallbacks.add(callback);
  }

  @override
  void removeOnWebMessageReceivedCallback(WebkitMessageCallback callback) {
    _onWebMessageReceivedCallbacks.remove(callback);
  }

  @override
  void setOnWebProcessTerminatedCallback(WebkitProcessTerminatedCallback? callback) {
    _onWebProcessTerminated = callback;
  }

  @override
  void close() {
    if (_closed) return;
    _send('close');
  }

  @override
  Future<String?> evaluateJavaScript(String javaScript) {
    return _channel.invokeMethod<String>(
      'evaluateJavaScript',
      _args(<String, Object?>{'javaScriptString': javaScript}),
    );
  }

  @override
  Future<List<WebkitCookie>> getAllCookies() async {
    final result = await _channel.invokeListMethod<Map<Object?, Object?>>('getAllCookies', _args());
    return result
            ?.map((Map<Object?, Object?> e) => WebkitCookie.fromJson(e.cast<String, dynamic>()))
            .toList() ??
        <WebkitCookie>[];
  }

  @override
  Future<void> clearCookies() => _channel.invokeMethod<void>('clearCookies', _args());

  @override
  Future<void> clearWebsiteData() => _channel.invokeMethod<void>('clearWebsiteData', _args());
}
