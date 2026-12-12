import 'dart:convert';

import 'package:webkit_webview/webkit_webview.dart';

/// User scripts that report media sources, in the style of video scrapers: playlists read by
/// XHR or fetch, `<video>` sources (also in iframes and added later) and iframe sources.
///
/// Each finding is posted to `msgToNative`; [CapturedSource.parse] reads the messages.
const List<WebkitUserScript> kCaptureScripts = <WebkitUserScript>[
  WebkitUserScript(
    source: _kPlaylistHook,
    injectionTime: WebkitUserScriptInjectionTime.documentStart,
  ),
  WebkitUserScript(source: _kIframeScan),
  WebkitUserScript(source: _kVideoScan),
];

enum CapturedKind { playlist, video, iframe }

class CapturedSource {
  const CapturedSource(this.kind, this.url);

  final CapturedKind kind;
  final String url;

  /// Reads a message posted by [kCaptureScripts]; null for any other message.
  static CapturedSource? parse(String message) {
    if (message.startsWith('playlistMessage:')) {
      final data = jsonDecode(message.substring('playlistMessage:'.length)) as Map<String, Object?>;
      return CapturedSource(CapturedKind.playlist, data['url']! as String);
    }
    if (message.startsWith('videoMessage:')) {
      return CapturedSource(CapturedKind.video, message.substring('videoMessage:'.length));
    }
    if (message.startsWith('iframeMessage:')) {
      return CapturedSource(CapturedKind.iframe, message.substring('iframeMessage:'.length));
    }
    return null;
  }

  @override
  String toString() => '${kind.name}: $url';

  @override
  bool operator ==(Object other) =>
      other is CapturedSource && other.kind == kind && other.url == url;

  @override
  int get hashCode => Object.hash(kind, url);
}

const String _kPlaylistHook = r'''
  (() => {
    function post(url, method) {
      window.webkit.messageHandlers.msgToNative.postMessage(
          'playlistMessage:' + JSON.stringify({ url: String(url), method: String(method) }));
    }
    const fetchMethods = new WeakMap();
    const originalFetch = window.fetch;
    if (originalFetch) {
      window.fetch = function (input, init) {
        const method = String((init && init.method) || (input && input.method) || 'GET').toUpperCase();
        return originalFetch.apply(window, arguments).then((response) => {
          fetchMethods.set(response, method);
          return response;
        });
      };
    }
    const originalText = window.Response.prototype.text;
    window.Response.prototype.text = function () {
      return originalText.call(this).then((text) => {
        if (text.trim().startsWith('#EXTM3U')) post(this.url, fetchMethods.get(this) || 'GET');
        return text;
      });
    };
    const originalOpen = window.XMLHttpRequest.prototype.open;
    window.XMLHttpRequest.prototype.open = function (...args) {
      this.addEventListener('load', () => {
        try {
          if (this.responseText.trim().startsWith('#EXTM3U')) {
            post(new URL(args[1], location.href).href, args[0]);
          }
        } catch (_) {}
      });
      return originalOpen.apply(this, args);
    };
  })();
''';

const String _kIframeScan = r'''
  for (const iframe of document.getElementsByTagName('iframe')) {
    const src = iframe.getAttribute('src');
    if (src) window.webkit.messageHandlers.msgToNative.postMessage('iframeMessage:' + new URL(src, location.href).href);
  }
''';

const String _kVideoScan = r'''
  (() => {
    const seen = new Set();
    function report(video) {
      let src = video.getAttribute('src');
      if (!src) {
        const source = video.querySelector('source[src]');
        src = source && source.getAttribute('src');
      }
      if (!src || src.startsWith('blob:')) return;
      const url = new URL(src, location.href).href;
      if (seen.has(url)) return;
      seen.add(url);
      window.webkit.messageHandlers.msgToNative.postMessage('videoMessage:' + url);
    }
    document.querySelectorAll('video').forEach(report);
    new MutationObserver((mutations) => {
      for (const mutation of mutations) {
        if (mutation.type === 'attributes' && mutation.target.nodeName === 'VIDEO') report(mutation.target);
        mutation.addedNodes.forEach((node) => {
          if (node.nodeName === 'VIDEO') report(node);
          if (node.querySelectorAll) node.querySelectorAll('video').forEach(report);
        });
      }
    }).observe(document.body, { childList: true, subtree: true, attributes: true, attributeFilter: ['src'] });
  })();
''';
