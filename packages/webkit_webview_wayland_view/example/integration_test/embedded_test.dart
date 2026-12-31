// End-to-end tests of webviews embedded through wayland_native_view.
//
// Run on a Linux desktop with WebKitGTK installed:
//   cd example && flutter test integration_test -d linux

import 'dart:async';
import 'dart:io';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:webkit_webview_wayland_view/webkit_webview_wayland_view.dart';

const Size kViewSize = Size(800, 500);

const String kPage = r'''
<!doctype html>
<html>
<head>
<meta charset="utf-8">
<title>embedded</title>
<style>
  html, body { margin: 0; background: #fafafa; }
  #field { position: absolute; left: 20px; top: 20px; width: 300px; height: 40px; font-size: 20px; }
  #button { position: absolute; left: 20px; top: 100px; width: 200px; height: 60px; }
  #fullscreen { position: absolute; left: 260px; top: 100px; width: 200px; height: 60px; }
</style>
</head>
<body>
<input id="field">
<button id="button">click</button>
<button id="fullscreen">fullscreen</button>
<script>
  const post = (m) => window.webkit.messageHandlers.msgToNative.postMessage(m);
  document.cookie = 'embedded=1; path=/';
  document.getElementById('button').addEventListener('click', () => post('clicked'));
  document.getElementById('fullscreen').addEventListener('click', () => {
    if (document.fullscreenElement) document.exitFullscreen();
    else document.documentElement.requestFullscreen();
  });
  document.addEventListener('fullscreenchange', () => post('fullscreen:' + (document.fullscreenElement ? 1 : 0)));
  window.addEventListener('load', () => post('ready'));
</script>
</body>
</html>
''';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  late HttpServer server;
  late Uri page;

  setUp(() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest request) {
      request.response.headers.contentType = ContentType.html;
      if (request.uri.path == '/next') {
        request.response.write('<!doctype html><title>next</title><p>next</p>');
      } else {
        request.response.write(kPage);
      }
      request.response.close();
    });
    page = Uri.parse('http://127.0.0.1:${server.port}/');
  });

  tearDown(() => server.close(force: true));

  Future<void> waitFor(
    WidgetTester tester,
    FutureOr<bool> Function() condition,
    String Function() what, {
    Duration timeout = const Duration(seconds: 20),
  }) async {
    final deadline = DateTime.now().add(timeout);
    while (!await condition()) {
      if (DateTime.now().isAfter(deadline)) fail('timed out waiting for ${what()}');
      await tester.pump(const Duration(milliseconds: 50));
    }
  }

  Future<WebkitEmbeddedWebview> show(
    WidgetTester tester,
    GlobalKey key, {
    WebkitConfiguration configuration = const WebkitConfiguration(),
  }) async {
    final webview = await WebkitWindow.createEmbedded(configuration: configuration);
    await tester.pumpWidget(
      MaterialApp(
        home: Align(
          alignment: Alignment.topLeft,
          child: SizedBox.fromSize(
            size: kViewSize,
            child: WebkitView(key: key, webview: webview),
          ),
        ),
      ),
    );
    return webview;
  }

  testWidgets('an embedded page is laid out in the view, takes input and runs scripts', (
    WidgetTester tester,
  ) async {
    // Registered by the generated plugin registrant, as in an application.
    expect(WebkitWindow.isEmbeddingAvailable, isTrue);
    final key = GlobalKey();
    final webview = await show(tester, key);
    expect(webview, isA<WebkitWaylandController>());
    final messages = <String>[];
    webview.addOnWebMessageReceivedCallback(messages.add);
    webview.launch(page.toString());
    await waitFor(tester, () => messages.contains('ready'), () => 'the page: $messages');
    await waitFor(
      tester,
      () async => await webview.evaluateJavaScript('innerWidth + "x" + innerHeight') == '"800x500"',
      () => 'the page to follow the view size',
    );

    final origin = tester.getTopLeft(find.byKey(key));
    var pointer = 1;
    Future<void> click(Offset local) async {
      final position = origin + local;
      await tester.sendEventToBinding(
        PointerHoverEvent(kind: PointerDeviceKind.mouse, device: 5, position: position),
      );
      await tester.sendEventToBinding(
        PointerDownEvent(
          kind: PointerDeviceKind.mouse,
          device: 5,
          pointer: ++pointer,
          position: position,
          buttons: kPrimaryButton,
        ),
      );
      await tester.pump(const Duration(milliseconds: 30));
      await tester.sendEventToBinding(
        PointerUpEvent(
          kind: PointerDeviceKind.mouse,
          device: 5,
          pointer: pointer,
          position: position,
        ),
      );
      await tester.pump();
    }

    await click(const Offset(120, 130));
    await waitFor(tester, () => messages.contains('clicked'), () => 'the click: $messages');

    await click(const Offset(170, 40));
    await tester.pump(const Duration(milliseconds: 200));
    for (final ch in 'wayland'.split('')) {
      await tester.sendKeyEvent(LogicalKeyboardKey(ch.codeUnitAt(0)), platform: 'linux');
    }
    await waitFor(
      tester,
      () async =>
          await webview.evaluateJavaScript('document.getElementById("field").value') == '"wayland"',
      () => 'the typed text',
    );

    // Fullscreen is granted at the view's size and reported.
    await click(const Offset(360, 130));
    await waitFor(tester, () => messages.contains('fullscreen:1'), () => 'fullscreen: $messages');
    await waitFor(tester, () => webview.isFullscreen.value, () => 'isFullscreen');
    await click(const Offset(360, 130));
    await waitFor(tester, () => messages.contains('fullscreen:0'), () => 'leaving: $messages');
    await waitFor(tester, () => !webview.isFullscreen.value, () => 'isFullscreen to clear');

    final cookies = await webview.getAllCookies();
    expect(cookies.map((WebkitCookie c) => c.name), contains('embedded'));

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
    final controller = webview as WebkitWaylandController;
    await waitFor(tester, () => controller.viewController.isDisposed, () => 'the view to go');
  });

  testWidgets('an embedded webview loads HTML over the host channel', (WidgetTester tester) async {
    final key = GlobalKey();
    final webview = await show(
      tester,
      key,
      configuration: const WebkitConfiguration(userAgent: 'EmbeddedAgent/1.0'),
    );
    final messages = <String>[];
    webview.addOnWebMessageReceivedCallback(messages.add);
    webview.loadHtml(
      kPage.replaceFirst('<title>embedded</title>', '<title>inline</title>'),
      baseUrl: page.toString(),
    );
    await waitFor(
      tester,
      () => messages.contains('ready'),
      () => 'inline embedded page: $messages',
    );
    expect(await webview.evaluateJavaScript('document.title'), '"inline"');
    expect(await webview.evaluateJavaScript('location.href'), '"$page"');
    await waitFor(
      tester,
      () =>
          webview.url.value == page.toString() &&
          webview.title.value == 'inline' &&
          webview.progress.value == 1.0,
      () =>
          'embedded state: url=${webview.url.value} title=${webview.title.value} progress=${webview.progress.value}',
    );
    expect(await webview.evaluateJavaScript('navigator.userAgent'), '"EmbeddedAgent/1.0"');

    await webview.setUserAgent('EmbeddedAgent/2.0');
    expect(await webview.evaluateJavaScript('navigator.userAgent'), '"EmbeddedAgent/2.0"');
    await webview.setUserAgent(null);
    expect(await webview.evaluateJavaScript('navigator.userAgent'), isNot('"EmbeddedAgent/2.0"'));

    // Async navigation interception over the host D-Bus connection.
    final next = page.resolve('/next').toString();
    final blocked = <String>[];
    webview.setOnNavigationRequestCallback((WebkitNavigationRequest request) async {
      await Future<void>.delayed(const Duration(milliseconds: 20));
      if (request.url == next) {
        blocked.add(request.url);
        return false;
      }
      return true;
    });
    await webview.evaluateJavaScript("location.href = '$next'");
    await waitFor(tester, () => blocked.contains(next), () => 'blocked: $blocked');
    await tester.pump(const Duration(milliseconds: 300));
    expect(await webview.evaluateJavaScript('document.title'), '"inline"');
    webview.setOnNavigationRequestCallback(null);
    await webview.evaluateJavaScript("location.href = '$next'");
    await waitFor(
      tester,
      () async => await webview.evaluateJavaScript('document.title') == '"next"',
      () => 'unblocked navigation to $next',
    );

    webview.close();
    await webview.onClose.timeout(const Duration(seconds: 10));
    final controller = webview as WebkitWaylandController;
    await waitFor(tester, () => controller.viewController.isDisposed, () => 'the view to go');
  });

  testWidgets('an incognito embedded webview does not share storage', (WidgetTester tester) async {
    final key = 'incognito_${DateTime.now().microsecondsSinceEpoch}';
    final secretKey = '${key}_secret';
    final normal = await show(tester, GlobalKey());
    final normalMessages = <String>[];
    normal.addOnWebMessageReceivedCallback(normalMessages.add);
    normal.launch(page.toString());
    await waitFor(tester, () => normalMessages.contains('ready'), () => 'normal embedded page');
    await normal.evaluateJavaScript("localStorage.setItem('$key', 'normal')");
    normal.close();
    await normal.onClose.timeout(const Duration(seconds: 10));

    final incognito = await show(
      tester,
      GlobalKey(),
      configuration: const WebkitConfiguration(incognito: true),
    );
    final incognitoMessages = <String>[];
    incognito.addOnWebMessageReceivedCallback(incognitoMessages.add);
    incognito.launch(page.toString());
    await waitFor(
      tester,
      () => incognitoMessages.contains('ready'),
      () => 'incognito embedded page',
    );
    expect(await incognito.evaluateJavaScript("localStorage.getItem('$key')"), 'null');
    await incognito.evaluateJavaScript("localStorage.setItem('$secretKey', 'secret')");
    incognito.close();
    await incognito.onClose.timeout(const Duration(seconds: 10));

    // Control group: confirm normal storage actually persisted across host processes, while the
    // incognito write did not.
    final normal2 = await show(tester, GlobalKey());
    final normal2Messages = <String>[];
    normal2.addOnWebMessageReceivedCallback(normal2Messages.add);
    normal2.launch(page.toString());
    await waitFor(tester, () => normal2Messages.contains('ready'), () => 'second normal page');
    expect(await normal2.evaluateJavaScript("localStorage.getItem('$key')"), '"normal"');
    expect(await normal2.evaluateJavaScript("localStorage.getItem('$secretKey')"), 'null');

    // Non-destructive clearing works inside the embedded host process without closing it.
    await normal2.evaluateJavaScript("document.cookie = 'host=1; path=/'");
    await normal2.clearCookies();
    expect(await normal2.getAllCookies(), isEmpty);
    expect(await normal2.evaluateJavaScript("localStorage.getItem('$key')"), '"normal"');
    await normal2.clearWebsiteData();
    expect(await normal2.evaluateJavaScript("localStorage.getItem('$key')"), 'null');

    normal2.close();
    await normal2.onClose.timeout(const Duration(seconds: 10));
    final controller = normal2 as WebkitWaylandController;
    await waitFor(tester, () => controller.viewController.isDisposed, () => 'the view to go');
  });

  testWidgets('a host that dies is reported as a crash and closes the webview', (
    WidgetTester tester,
  ) async {
    final key = GlobalKey();
    final webview = await show(tester, key) as WebkitWaylandController;
    final reasons = <WebkitProcessTerminationReason>[];
    webview.setOnWebProcessTerminatedCallback(reasons.add);
    final messages = <String>[];
    webview.addOnWebMessageReceivedCallback(messages.add);
    webview.launch(page.toString());
    await waitFor(tester, () => messages.contains('ready'), () => 'the page');
    // The page's window belongs to the host process, not to this one.
    final hostPid = webview.viewController.toplevel.value!.pid;
    expect(hostPid, isNot(0));
    expect(hostPid, isNot(pid));
    Process.killPid(hostPid, ProcessSignal.sigkill);
    await waitFor(tester, () => reasons.isNotEmpty, () => 'the crash report');
    expect(reasons, <WebkitProcessTerminationReason>[WebkitProcessTerminationReason.crashed]);
    await webview.onClose.timeout(const Duration(seconds: 10));
    await waitFor(tester, () => webview.viewController.isDisposed, () => 'the view to go');
  });
}
