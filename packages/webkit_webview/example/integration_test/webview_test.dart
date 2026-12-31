// End-to-end tests of webkit_webview against the local test site (lib/test_site.dart).
//
// Run on a Linux desktop with WebKitGTK and GStreamer (VP8/Vorbis) installed:
//   cd example && flutter test integration_test -d linux

import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:webkit_webview/webkit_webview.dart';
import 'package:webkit_webview_example/capture_scripts.dart';
import 'package:webkit_webview_example/test_site.dart';

/// Waits for [condition], failing with [what] after [timeout].
Future<void> waitFor(
  FutureOr<bool> Function() condition,
  String Function() what, {
  Duration timeout = const Duration(seconds: 20),
}) async {
  final deadline = DateTime.now().add(timeout);
  while (!await condition()) {
    if (DateTime.now().isAfter(deadline)) fail('timed out waiting for ${what()}');
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
}

Future<Map<String, Object?>> report(WebkitWebview webview) async {
  final json = await webview.evaluateJavaScript('window.report ? window.report() : null');
  if (json == null || json == 'null') return <String, Object?>{};
  return jsonDecode(json) as Map<String, Object?>;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late TestSite site;

  setUp(() async {
    site = await TestSite.start();
  });

  tearDown(() => site.close());

  testWidgets('headless pages run and play as if shown, and scripts capture their media', (
    WidgetTester tester,
  ) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(
        headless: true,
        windowWidth: 800,
        windowHeight: 600,
        userScripts: kCaptureScripts,
      ),
    );
    final captured = <CapturedSource>{};
    webview.addOnWebMessageReceivedCallback((String message) {
      final source = CapturedSource.parse(message);
      if (source != null) captured.add(source);
    });
    webview.launch(site.url('/player.html').toString());

    String at(String path) => site.url(path).toString();
    final expected = <CapturedSource>{
      CapturedSource(CapturedKind.playlist, at('/list.m3u8?via=xhr')),
      CapturedSource(CapturedKind.playlist, at('/list.m3u8?via=fetch')),
      CapturedSource(CapturedKind.iframe, at('/frame.html')),
      CapturedSource(CapturedKind.video, at('/clip.webm?muted=1')),
      CapturedSource(CapturedKind.video, at('/clip.webm?lazy=1')),
      CapturedSource(CapturedKind.video, at('/clip.webm?animated=1')),
      CapturedSource(CapturedKind.video, at('/clip.webm?frame=1')),
    };
    await waitFor(
      () => captured.containsAll(expected),
      () => 'captured sources: missing ${expected.difference(captured)}; got $captured',
    );

    // Every player plays, including the one with sound, the one started by script, the lazy
    // ones and the one in the iframe.
    const videos = <String>['muted', 'sound', 'scripted', 'lazyVideo', 'animatedVideo', 'framed'];
    var state = <String, Object?>{};
    bool playing(String id) {
      final video = (state['videos'] as Map<String, Object?>?)?[id] as Map<String, Object?>?;
      return video != null && video['paused'] == false && (video['time']! as num) > 0.5;
    }

    await waitFor(() async {
      state = await report(webview);
      return videos.every(playing);
    }, () => 'all videos to play: $state');

    expect(state['hidden'], isFalse);
    expect(state['visibility'], <Object?>['visible']);
    expect(state['intersected'], isTrue);
    expect(state['errors'], isEmpty);
    // The page is painted up to 30 times a second.
    expect(state['framesPerSecond']! as num, greaterThan(20), reason: 'requestAnimationFrame');
    expect(state['ticksPerSecond']! as num, greaterThan(8), reason: 'timers are not throttled');

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('a headless page that may not autoplay does not', (WidgetTester tester) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(
        headless: true,
        autoplayPolicy: WebkitAutoplayPolicy.deny,
      ),
    );
    webview.launch(site.url('/player.html').toString());
    var state = <String, Object?>{};
    await waitFor(() async {
      state = await report(webview);
      return (state['seconds'] as num? ?? 0) > 3;
    }, () => 'the page to run: $state');
    final videos = state['videos']! as Map<String, Object?>;
    expect((videos['muted']! as Map<String, Object?>)['paused'], isTrue);
    expect((videos['sound']! as Map<String, Object?>)['paused'], isTrue);
    expect(state['errors'], contains(startsWith('scripted: NotAllowedError')));
    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('a headless page that is slow to paint loads, runs scripts and renders', (
    WidgetTester tester,
  ) async {
    // Large enough for a paint to outlast the frame interval on many machines.
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(
        headless: true,
        windowWidth: 3840,
        windowHeight: 2160,
      ),
    );
    Future<String?> evaluate(String script) =>
        webview.evaluateJavaScript(script).timeout(const Duration(seconds: 10));

    webview.launch(site.url('/plain.html').toString());
    await waitFor(
      () async => await evaluate('document.title') == '"plain"',
      () => 'the page to load',
    );

    // Every frame changes the page, so the next one only comes once this one was painted.
    await evaluate('''
      window.painted = 0;
      (function frame() {
        document.getElementById('text').textContent = ++window.painted;
        requestAnimationFrame(frame);
      })()''');
    await waitFor(
      () async => int.parse((await evaluate('window.painted'))!) > 20,
      () => 'the page to render frames',
    );

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('a window navigates, reports events, runs scripts and returns cookies', (
    WidgetTester tester,
  ) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(title: 'webkit_webview test', windowWidth: 640),
    );
    final messages = <String>[];
    final requested = <String>[];
    final history = <List<bool>>[];
    var started = 0;
    var completed = 0;
    webview
      ..addOnWebMessageReceivedCallback(messages.add)
      ..setOnUrlRequestCallback((String url) {
        requested.add(url);
        return true;
      })
      ..setOnHistoryChangedCallback(
        (bool back, bool forward) => history.add(<bool>[back, forward]),
      );
    webview.isNavigating.addListener(() {
      if (webview.isNavigating.value) {
        started++;
      } else {
        completed++;
      }
    });

    final plain = site.url('/plain.html').toString();
    webview.launch(plain);
    await waitFor(() => messages.contains('plain:loaded') && completed >= 1, () => '$messages');
    expect(started, greaterThanOrEqualTo(1));
    expect(requested, contains(plain));
    await waitFor(
      () =>
          webview.url.value == plain &&
          webview.title.value == 'plain' &&
          webview.progress.value == 1.0,
      () =>
          'page state: url=${webview.url.value} title=${webview.title.value} progress=${webview.progress.value}',
    );

    // Scripts and their JSON results.
    expect(await webview.evaluateJavaScript('document.title'), '"plain"');
    expect(
      await webview.evaluateJavaScript('({a: 1, b: [true, null]})'),
      '{"a":1,"b":[true,null]}',
    );
    expect(await webview.evaluateJavaScript('undefined'), isNull);
    await expectLater(
      webview.evaluateJavaScript('throw new Error("boom")'),
      throwsA(isA<PlatformException>()),
    );

    // Cookies set by the page's response.
    final cookies = {for (final c in await webview.getAllCookies()) c.name: c};
    expect(cookies['visited']!.value, 'yes');
    expect(cookies['visited']!.expires, isNull);
    expect(cookies['remembered']!.httpOnly, isTrue);
    expect(cookies['remembered']!.expires, isNotNull);

    // User agent suffix.
    await webview.setUserAgent('Agent WebkitWebviewTest/1');
    expect(
      await webview.evaluateJavaScript('navigator.userAgent'),
      endsWith(' WebkitWebviewTest/1"'),
    );

    // History.
    await webview.evaluateJavaScript("document.getElementById('next').click()");
    await waitFor(
      () async => await webview.evaluateJavaScript('document.title') == '"second"',
      () => 'the second page',
    );
    expect(history.last, <bool>[true, false]);
    await webview.back();
    await waitFor(
      () async => await webview.evaluateJavaScript('document.title') == '"plain"',
      () => 'going back',
    );
    expect(history.last, <bool>[false, true]);

    // A script added later runs on the next document.
    webview.addScriptToExecuteOnDocumentCreated('window.injected = 42;');
    await webview.reload();
    await waitFor(
      () async => await webview.evaluateJavaScript('window.injected') == '42',
      () => 'the injected script',
    );

    // SPA history.pushState updates url; navigating to a page without <title> clears title.
    final pushed = site.url('/spa').toString();
    await webview.evaluateJavaScript("history.pushState({}, '', '/spa')");
    await waitFor(() => webview.url.value == pushed, () => 'pushed url: ${webview.url.value}');
    webview.loadHtml('<!doctype html><p>untitled</p>');
    await waitFor(() => webview.title.value.isEmpty, () => 'cleared title: ${webview.title.value}');

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('loadHtml renders HTML and resolves relative URLs against baseUrl', (
    WidgetTester tester,
  ) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final messages = <String>[];
    webview.addOnWebMessageReceivedCallback(messages.add);

    webview.loadHtml(
      '<!doctype html><meta charset="utf-8"><title>inline</title>'
      '<p id="msg">你好</p>'
      '<script>window.webkit.messageHandlers.msgToNative.postMessage("html:" + document.getElementById("msg").textContent);</script>',
    );
    await waitFor(() => messages.contains('html:你好'), () => 'inline html: $messages');
    expect(await webview.evaluateJavaScript('document.title'), '"inline"');
    expect(await webview.evaluateJavaScript('location.href'), '"about:blank"');

    final base = site.url('/').toString();
    webview.loadHtml(
      '<!doctype html><meta charset="utf-8"><title>based</title>'
      '<a id="link" href="/plain.html">plain</a>',
      baseUrl: base,
    );
    await waitFor(
      () async => await webview.evaluateJavaScript('document.title') == '"based"',
      () => 'html with baseUrl',
    );
    expect(await webview.evaluateJavaScript('location.href'), '"$base"');
    expect(
      await webview.evaluateJavaScript("document.getElementById('link').href"),
      '"${site.url('/plain.html')}"',
    );

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('userAgent replaces the user agent and null restores the default', (
    WidgetTester tester,
  ) async {
    final defaultView = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final defaultUa = await defaultView.evaluateJavaScript('navigator.userAgent');
    defaultView.close();
    await defaultView.onClose.timeout(const Duration(seconds: 10));

    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true, userAgent: 'InitialAgent/1.0'),
    );
    expect(await webview.evaluateJavaScript('navigator.userAgent'), '"InitialAgent/1.0"');

    await webview.setUserAgent('ReplacedAgent/2.0');
    expect(await webview.evaluateJavaScript('navigator.userAgent'), '"ReplacedAgent/2.0"');

    await webview.setUserAgent(null);
    expect(await webview.evaluateJavaScript('navigator.userAgent'), defaultUa);

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('onNavigationRequest asynchronously allows and cancels navigations', (
    WidgetTester tester,
  ) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final requests = <WebkitNavigationRequest>[];
    final requestedUrls = <String>[];
    final plain = site.url('/plain.html').toString();
    final second = site.url('/second.html').toString();
    var allowSecond = false;
    Future<bool> decide(WebkitNavigationRequest request) async {
      requests.add(request);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (request.url == second) return allowSecond;
      return true;
    }

    webview
      ..setOnUrlRequestCallback((String url) {
        requestedUrls.add(url);
        return true;
      })
      ..setOnNavigationRequestCallback(decide);

    webview.launch(plain);
    await waitFor(
      () async => await webview.evaluateJavaScript('document.title') == '"plain"',
      () => 'allowed navigation',
    );
    final initial = requests.singleWhere((WebkitNavigationRequest r) => r.url == plain);
    expect(initial.isNewWindow, isFalse);
    expect(initial.isUserGesture, isFalse);

    // Navigating to the blocked URL is cancelled, keeps the page on plain.html, and still reports
    // onUrlRequested.
    requests.clear();
    requestedUrls.clear();
    await webview.evaluateJavaScript("document.getElementById('next').click()");
    await waitFor(
      () => requests.any((WebkitNavigationRequest r) => r.url == second),
      () => 'blocked navigation request: ${requests.map((r) => r.url).toList()}',
    );
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await webview.evaluateJavaScript('document.title'), '"plain"');
    final blockedLink = requests.singleWhere((WebkitNavigationRequest r) => r.url == second);
    expect(blockedLink.isNewWindow, isFalse);
    expect(requestedUrls, contains(second));

    // Returning true allows the normal link navigation to proceed.
    allowSecond = true;
    await webview.evaluateJavaScript("document.getElementById('next').click()");
    await waitFor(
      () async => await webview.evaluateJavaScript('document.title') == '"second"',
      () => 'allowed link navigation',
    );

    // target="_blank" and script-initiated window.open() are decided once by the callback.
    final base = site.url('/').toString();
    final blankHtml =
        '<!doctype html><meta charset="utf-8"><title>opener</title>'
        '<a id="blank" target="_blank" href="/second.html">blank</a>';

    for (final script in <String>[
      "document.getElementById('blank').click()",
      "void window.open('/second.html', '_blank')",
    ]) {
      webview.loadHtml(blankHtml, baseUrl: base);
      await waitFor(
        () async => await webview.evaluateJavaScript('document.title') == '"opener"',
        () => 'opener page for $script',
      );

      requests.clear();
      requestedUrls.clear();
      allowSecond = false;
      await webview.evaluateJavaScript(script);
      await waitFor(
        () => requests.any((WebkitNavigationRequest r) => r.url == second),
        () => 'cancelled new window for $script: ${requests.map((r) => r.url).toList()}',
      );
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await webview.evaluateJavaScript('document.title'), '"opener"');
      final cancelled = requests.where((WebkitNavigationRequest r) => r.url == second).toList();
      expect(cancelled, hasLength(1), reason: script);
      expect(cancelled.single.isNewWindow, isTrue, reason: script);
      expect(cancelled.single.isUserGesture, isTrue, reason: script);
      expect(requestedUrls, contains(second), reason: script);

      // Allowing opens the URL in this view and invokes the callback only once.
      requests.clear();
      allowSecond = true;
      await webview.evaluateJavaScript(script);
      await waitFor(
        () async => await webview.evaluateJavaScript('document.title') == '"second"',
        () => 'allowed new window for $script',
      );
      await Future<void>.delayed(const Duration(milliseconds: 200));
      final allowed = requests.where((WebkitNavigationRequest r) => r.url == second).toList();
      expect(allowed, hasLength(1), reason: script);
      expect(allowed.single.isNewWindow, isTrue, reason: script);
      expect(allowed.single.isUserGesture, isTrue, reason: script);
    }

    // A stale isNewWindow approval resolved after stop() must not navigate the page.
    webview.loadHtml(blankHtml, baseUrl: base);
    await waitFor(
      () async => await webview.evaluateJavaScript('document.title') == '"opener"',
      () => 'opener page for stale approval',
    );
    final pendingBlank = Completer<bool>();
    final blankSeen = Completer<void>();
    webview.setOnNavigationRequestCallback((WebkitNavigationRequest request) {
      if (request.url == second && request.isNewWindow) {
        if (!blankSeen.isCompleted) blankSeen.complete();
        return pendingBlank.future;
      }
      return true;
    });
    await webview.evaluateJavaScript("document.getElementById('blank').click()");
    await blankSeen.future.timeout(const Duration(seconds: 10));
    await webview.stop();
    pendingBlank.complete(true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await webview.evaluateJavaScript('document.title'), '"opener"');

    // A normal navigation decision completed right after stop() must also be ignored in FIFO order.
    final pendingNormal = Completer<bool>();
    final normalSeen = Completer<void>();
    webview.setOnNavigationRequestCallback((WebkitNavigationRequest request) {
      if (request.url == second && !request.isNewWindow) {
        if (!normalSeen.isCompleted) normalSeen.complete();
        return pendingNormal.future;
      }
      return true;
    });
    await webview.evaluateJavaScript("location.href = '$second'");
    await normalSeen.future.timeout(const Duration(seconds: 10));
    final stopFuture = webview.stop();
    pendingNormal.complete(true);
    await stopFuture;
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await webview.evaluateJavaScript('document.title'), '"opener"');

    // A later navigation makes a pending request void, however late it is allowed.
    final superseded = Completer<bool>();
    webview.setOnNavigationRequestCallback(
      (WebkitNavigationRequest request) => request.url == second ? superseded.future : true,
    );
    webview.launch(second);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    webview.launch(plain);
    await waitFor(() => webview.title.value == 'plain', () => 'the later navigation');
    superseded.complete(true);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    expect(await webview.evaluateJavaScript('document.title'), '"plain"');

    // New windows no user asked for are dropped, with or without a callback.
    for (final popup in <String>[
      'document.getElementById("blank").click()',
      'window.open("/second.html", "_blank")',
    ]) {
      final popups = <String>[];
      webview.setOnNavigationRequestCallback((WebkitNavigationRequest request) {
        if (request.url == second) popups.add(request.url);
        return true;
      });
      webview.loadHtml(
        '<!doctype html><meta charset="utf-8"><title>auto</title>'
        '<a id="blank" target="_blank" href="/second.html">blank</a>'
        '<script>setTimeout(() => { $popup; document.title = "tried"; }, 0);</script>',
        baseUrl: base,
      );
      await waitFor(() => webview.title.value == 'tried', () => 'the script to run: $popup');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(await webview.evaluateJavaScript('document.title'), '"tried"');
      expect(popups, isEmpty, reason: popup);
    }

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('a cancelled first navigation leaves no url', (WidgetTester tester) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final urls = <String?>[];
    webview.url.addListener(() => urls.add(webview.url.value));
    webview.setOnNavigationRequestCallback((_) => false);
    webview.launch('bilibili://video/1');
    await waitFor(() => urls.length >= 2, () => 'the url to be reset: $urls');
    expect(urls, <String?>['bilibili://video/1', null]);

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('incognito webviews use an isolated ephemeral context', (WidgetTester tester) async {
    final normal = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final incognito = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true, incognito: true),
    );
    final key = 'incognito_${DateTime.now().microsecondsSinceEpoch}';

    normal.launch(site.url('/plain.html').toString());
    await waitFor(() async => normal.title.value == 'plain', () => 'normal page to load');
    await normal.evaluateJavaScript("localStorage.setItem('$key', 'normal')");
    final normalCookies = (await normal.getAllCookies()).map((WebkitCookie c) => c.name);
    expect(normalCookies, contains('visited'));

    incognito.launch(site.url('/second.html').toString());
    await waitFor(() async => incognito.title.value == 'second', () => 'incognito page to load');
    expect(
      (await incognito.getAllCookies()).map((WebkitCookie c) => c.name),
      isNot(contains('visited')),
    );
    expect(await incognito.evaluateJavaScript("localStorage.getItem('$key')"), 'null');

    await incognito.evaluateJavaScript(
      "document.cookie = 'secret=1; path=/'; localStorage.setItem('$key', 'secret');",
    );
    expect(await incognito.evaluateJavaScript("localStorage.getItem('$key')"), '"secret"');
    expect((await incognito.getAllCookies()).map((WebkitCookie c) => c.name), contains('secret'));

    expect(await normal.evaluateJavaScript("localStorage.getItem('$key')"), '"normal"');
    expect(
      (await normal.getAllCookies()).map((WebkitCookie c) => c.name),
      isNot(contains('secret')),
    );

    normal.close();
    incognito.close();
    await Future.wait(<Future<void>>[
      normal.onClose,
      incognito.onClose,
    ]).timeout(const Duration(seconds: 10));
  });

  testWidgets('clearCookies and clearWebsiteData keep webviews open', (WidgetTester tester) async {
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final key = 'clear_${DateTime.now().microsecondsSinceEpoch}';
    webview.launch(site.url('/plain.html').toString());
    await waitFor(() => webview.title.value == 'plain', () => 'page to load');
    await webview.evaluateJavaScript("localStorage.setItem('$key', 'keep')");
    expect((await webview.getAllCookies()).map((WebkitCookie c) => c.name), contains('visited'));

    // clearCookies removes cookies without closing the webview or clearing localStorage.
    await webview.clearCookies();
    expect(await webview.getAllCookies(), isEmpty);
    expect(await webview.evaluateJavaScript("localStorage.getItem('$key')"), '"keep"');

    // Reloading sets cookies again; clearWebsiteData removes cookies and localStorage.
    await webview.reload();
    await waitFor(
      () async => (await webview.getAllCookies()).any((WebkitCookie c) => c.name == 'visited'),
      () => 'cookies restored on reload',
    );
    await webview.clearWebsiteData();
    expect(await webview.getAllCookies(), isEmpty);
    expect(await webview.evaluateJavaScript("localStorage.getItem('$key')"), 'null');

    // Static clearCookies / clearWebsiteData also work without closing open webviews.
    await webview.evaluateJavaScript(
      "document.cookie = 's=1; path=/'; localStorage.setItem('$key', 'static');",
    );
    await WebkitWindow.clearCookies();
    expect(await webview.getAllCookies(), isEmpty);
    expect(await webview.evaluateJavaScript("localStorage.getItem('$key')"), '"static"');
    await WebkitWindow.clearWebsiteData();
    expect(await webview.evaluateJavaScript("localStorage.getItem('$key')"), 'null');

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
  });

  testWidgets('clearAll closes every webview', (WidgetTester tester) async {
    final headless = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true),
    );
    final window = await WebkitWindow.create();
    await WebkitWindow.clearAll();
    await Future.wait(<Future<void>>[
      headless.onClose,
      window.onClose,
    ]).timeout(const Duration(seconds: 10));
  });
}
