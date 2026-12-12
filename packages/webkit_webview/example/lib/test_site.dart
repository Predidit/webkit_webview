import 'dart:io';

import 'package:flutter/services.dart';

/// A local site with the kinds of video players a scraper meets, served from memory.
///
/// `/player.html` has a muted autoplaying video, one with sound, one started by script, a lazy
/// player that loads its playlist (XHR) when an IntersectionObserver sees it, a player that
/// initialises from requestAnimationFrame and fetches its source (fetch), and an iframe whose
/// video gets its source from script. `window.report()` returns what the page observed.
class TestSite {
  TestSite._(this._server, this._clip);

  final HttpServer _server;
  final Uint8List _clip;

  /// Paths requested so far, in order.
  final List<String> requests = <String>[];

  static Future<TestSite> start() async {
    final clip = (await rootBundle.load('assets/clip.webm')).buffer.asUint8List();
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    final site = TestSite._(server, clip);
    server.listen(site._handle);
    return site;
  }

  Uri url(String path) => Uri.parse('http://127.0.0.1:${_server.port}$path');

  Future<void> close() => _server.close(force: true);

  Future<void> _handle(HttpRequest request) async {
    final response = request.response;
    requests.add(request.uri.toString());
    try {
      switch (request.uri.path) {
        case '/player.html':
          _text(response, ContentType.html, _kPlayerHtml);
        case '/frame.html':
          _text(response, ContentType.html, _kFrameHtml);
        case '/plain.html':
          response.headers.add('Set-Cookie', 'visited=yes; Path=/');
          response.headers.add('Set-Cookie', 'remembered=1; Path=/; Max-Age=3600; HttpOnly');
          _text(response, ContentType.html, _kPlainHtml);
        case '/second.html':
          _text(response, ContentType.html, '<!doctype html><title>second</title><p>second</p>');
        case '/api/source':
          _text(response, ContentType.json, '{"playlist": "/list.m3u8?via=fetch"}');
        case '/list.m3u8':
          _text(
            response,
            ContentType('application', 'vnd.apple.mpegurl'),
            '#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:4\n#EXTINF:4.0,\n'
            '/clip.webm\n#EXT-X-ENDLIST\n',
          );
        case '/clip.webm':
          _media(request, response);
        default:
          response.statusCode = HttpStatus.notFound;
      }
    } finally {
      await response.close();
    }
  }

  void _text(HttpResponse response, ContentType type, String body) {
    response.headers.contentType = type;
    response.write(body);
  }

  // GStreamer reads media with range requests.
  void _media(HttpRequest request, HttpResponse response) {
    response.headers.contentType = ContentType('video', 'webm');
    response.headers.set(HttpHeaders.acceptRangesHeader, 'bytes');
    final range = request.headers.value(HttpHeaders.rangeHeader);
    final match = range == null ? null : RegExp(r'bytes=(\d*)-(\d*)').firstMatch(range);
    if (match == null) {
      response.contentLength = _clip.length;
      response.add(_clip);
      return;
    }
    final start = int.tryParse(match.group(1)!) ?? 0;
    final end = (int.tryParse(match.group(2)!) ?? _clip.length - 1).clamp(0, _clip.length - 1);
    if (start > end) {
      response.statusCode = HttpStatus.requestedRangeNotSatisfiable;
      response.headers.set(HttpHeaders.contentRangeHeader, 'bytes */${_clip.length}');
      return;
    }
    response.statusCode = HttpStatus.partialContent;
    response.headers.set(HttpHeaders.contentRangeHeader, 'bytes $start-$end/${_clip.length}');
    response.contentLength = end - start + 1;
    response.add(_clip.sublist(start, end + 1));
  }
}

const String _kPlainHtml = r'''
<!doctype html>
<html><head><meta charset="utf-8"><title>plain</title></head>
<body>
<p id="text">plain page</p>
<a id="next" href="/second.html">next</a>
<script>
  window.webkit.messageHandlers.msgToNative.postMessage('plain:loaded');
</script>
</body></html>
''';

const String _kFrameHtml = r'''
<!doctype html>
<html><head><meta charset="utf-8"></head>
<body style="margin:0">
<video id="framed" muted autoplay loop playsinline width="160" height="90"></video>
<script>
  // The source is only known once a script has run, as on most embedded players.
  setTimeout(() => { document.getElementById('framed').src = '/clip.webm?frame=1'; }, 300);
</script>
</body></html>
''';

const String _kPlayerHtml = r'''
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<title>player</title>
<style>
  body { margin: 0; font-family: sans-serif; }
  video, iframe, .slot { width: 160px; height: 90px; display: inline-block; border: 0; }
</style>
</head>
<body>
<video id="muted" src="/clip.webm?muted=1" autoplay muted loop playsinline></video>
<video id="sound" src="/clip.webm?sound=1" autoplay loop playsinline></video>
<video id="scripted" src="/clip.webm?scripted=1" loop playsinline></video>
<div class="slot" id="lazy"></div>
<div class="slot" id="animated"></div>
<iframe id="frame" src="/frame.html"></iframe>
<script>
  const state = {
    start: performance.now(),
    frames: 0,
    ticks: 0,
    intersected: false,
    visibility: [document.visibilityState],
    played: {},
    errors: [],
  };

  (function frame() { state.frames++; requestAnimationFrame(frame); })();
  setInterval(() => state.ticks++, 100);
  document.addEventListener('visibilitychange', () => state.visibility.push(document.visibilityState));

  function watch(video) {
    video.addEventListener('playing', () => { state.played[video.id] = true; });
    video.addEventListener('error', () => state.errors.push(video.id + ': media error'));
  }
  document.querySelectorAll('video').forEach(watch);

  // Started by script without a user gesture.
  setTimeout(() => {
    document.getElementById('scripted').play().catch((e) => state.errors.push('scripted: ' + e.name));
  }, 300);

  function addVideo(slot, id, src) {
    const video = document.createElement('video');
    video.id = id;
    video.muted = true;
    video.loop = true;
    video.playsInline = true;
    video.src = src;
    watch(video);
    slot.appendChild(video);
    video.play().catch((e) => state.errors.push(id + ': ' + e.name));
  }

  // Loads its playlist only once it is on screen.
  new IntersectionObserver((entries, observer) => {
    if (!entries.some((e) => e.isIntersecting)) return;
    observer.disconnect();
    state.intersected = true;
    const xhr = new XMLHttpRequest();
    xhr.open('GET', '/list.m3u8?via=xhr');
    xhr.onload = () => addVideo(document.getElementById('lazy'), 'lazyVideo', '/clip.webm?lazy=1');
    xhr.send();
  }).observe(document.getElementById('lazy'));

  // Initialises after a few animation frames, fetching its source.
  let waited = 0;
  (function init() {
    if (++waited < 10) { requestAnimationFrame(init); return; }
    fetch('/api/source')
      .then((r) => r.json())
      .then((source) => fetch(source.playlist))
      .then((r) => r.text())
      .then(() => addVideo(document.getElementById('animated'), 'animatedVideo', '/clip.webm?animated=1'))
      .catch((e) => state.errors.push('animated: ' + e));
  })();

  window.report = () => {
    const seconds = (performance.now() - state.start) / 1000;
    const videos = {};
    document.querySelectorAll('video').forEach((v) => {
      videos[v.id] = { paused: v.paused, time: v.currentTime, ready: v.readyState, muted: v.muted };
    });
    const frameDocument = document.getElementById('frame').contentDocument;
    const framed = frameDocument && frameDocument.getElementById('framed');
    if (framed) {
      videos.framed = { paused: framed.paused, time: framed.currentTime, ready: framed.readyState, muted: framed.muted };
    }
    return {
      seconds: seconds,
      framesPerSecond: state.frames / seconds,
      ticksPerSecond: state.ticks / seconds,
      intersected: state.intersected,
      visibility: state.visibility,
      hidden: document.hidden,
      played: state.played,
      videos: videos,
      errors: state.errors,
    };
  };
</script>
</body>
</html>
''';
