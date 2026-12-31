import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wayland_native_view/wayland_native_view.dart';
import 'package:webkit_webview/webkit_webview_platform_interface.dart';
import 'package:webkit_webview_wayland_view/webkit_webview_wayland_view.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // wayland_native_view refuses to start anywhere but Linux.
  final String? skip = Platform.isLinux ? null : 'Linux only';

  const viewChannel = MethodChannel('wayland_native_view');
  const webviewChannel = MethodChannel('webkit_webview');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  var hostFails = false;

  setUp(() {
    calls.clear();
    hostFails = false;
    WebkitWebviewPlatform.instance = MethodChannelWebkitWebview();
    messenger.setMockMethodCallHandler(viewChannel, (MethodCall call) async {
      calls.add(call);
      if (call.method == 'create') {
        return <String, Object?>{
          'viewId': 3,
          'textureId': 9,
          'socketName': 'wnv-test-3',
          'socketPath': '/run/user/1000/wnv-test-3',
        };
      }
      return null;
    });
    messenger.setMockMethodCallHandler(webviewChannel, (MethodCall call) async {
      calls.add(call);
      if (call.method == 'create') {
        if (hostFails) throw PlatformException(code: 'host_failed', message: 'no host');
        return 21;
      }
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(viewChannel, null);
    messenger.setMockMethodCallHandler(webviewChannel, null);
    WebkitEmbedder.instance = null;
  });

  Future<void> send(MethodChannel channel, String method, Map<String, Object?> args) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  Map<Object?, Object?> argsOf(MethodCall call) => call.arguments as Map<Object?, Object?>;

  List<String> methods() => calls.map((MethodCall c) => c.method).toList();

  test('create starts a compositor, then a hosted webview on it', () async {
    final controller = await WebkitWaylandController.create(
      configuration: const WebkitConfiguration(title: 'page', incognito: true),
      environment: <String, String>{'EXTRA': '1'},
    );
    expect(methods(), <String>['create', 'create']);
    expect(calls[0].arguments, containsPair('shareClipboard', true));
    final hosted = argsOf(calls[1]);
    expect(hosted['title'], 'page');
    expect(hosted['incognito'], isTrue);
    final environment = hosted['hostEnvironment']! as Map<Object?, Object?>;
    expect(environment['WAYLAND_DISPLAY'], 'wnv-test-3');
    expect(environment['GDK_BACKEND'], 'wayland');
    expect(environment['EXTRA'], '1');
    expect(environment.containsKey('DISPLAY'), isFalse);
    expect(controller.viewController.socketName, 'wnv-test-3');

    calls.clear();
    controller.launch('https://example.com');
    controller.loadHtml('<p>hi</p>', baseUrl: 'https://example.com/');
    await controller.setUserAgent('CustomAgent/1.0');
    await controller.clearCookies();
    await controller.clearWebsiteData();
    controller.setOnNavigationRequestCallback((WebkitNavigationRequest request) async {
      return !request.url.startsWith('blocked:');
    });
    await send(webviewChannel, 'onNavigationRequest', <String, Object?>{
      'id': 21,
      'requestId': 7,
      'url': 'blocked:item',
      'isUserGesture': true,
      'isNewWindow': false,
    });
    await pumpEventQueue();
    expect(methods(), <String>[
      'launch',
      'loadHtml',
      'setUserAgent',
      'clearCookies',
      'clearWebsiteData',
      'setNavigationRequestEnabled',
      'completeNavigationRequest',
    ]);
    expect(argsOf(calls[0])['viewId'], 21);
    expect(argsOf(calls[1])['viewId'], 21);
    expect(argsOf(calls[1])['html'], '<p>hi</p>');
    expect(argsOf(calls[1])['baseUrl'], 'https://example.com/');
    expect(argsOf(calls[2])['viewId'], 21);
    expect(argsOf(calls[2])['userAgent'], 'CustomAgent/1.0');
    expect(argsOf(calls[3])['viewId'], 21);
    expect(argsOf(calls[4])['viewId'], 21);
    expect(argsOf(calls[5]), <String, Object?>{'viewId': 21, 'enabled': true});
    expect(argsOf(calls[6]), <String, Object?>{'viewId': 21, 'requestId': 7, 'allow': false});
  }, skip: skip);

  test('a failed host disposes the compositor', () async {
    hostFails = true;
    await expectLater(WebkitWaylandController.create(), throwsA(isA<PlatformException>()));
    expect(methods(), <String>['create', 'create', 'dispose']);
  }, skip: skip);

  test('fullscreen follows the page window', () async {
    final controller = await WebkitWaylandController.create();
    final changes = <bool>[];
    controller.isFullscreen.addListener(() => changes.add(controller.isFullscreen.value));
    Future<void> toplevel(String type, {bool fullscreen = false}) =>
        send(viewChannel, 'onEvent', <String, Object?>{
          'viewId': 3,
          'type': type,
          'toplevelId': 1,
          'pid': 42,
          'title': 'page',
          'appId': '',
          'width': 800,
          'height': 600,
          'fullscreen': fullscreen,
        });
    await toplevel('toplevelMapped');
    await toplevel('toplevelFullscreen', fullscreen: true);
    expect(controller.isFullscreen.value, isTrue);
    await toplevel('toplevelFullscreen');
    expect(changes, <bool>[true, false]);

    await send(webviewChannel, 'onUrlChanged', <String, Object?>{
      'id': 21,
      'url': 'https://example.com/',
    });
    await send(webviewChannel, 'onTitleChanged', <String, Object?>{'id': 21, 'title': 'Example'});
    await send(webviewChannel, 'onProgressChanged', <String, Object?>{'id': 21, 'progress': 0.75});
    expect(controller.url.value, 'https://example.com/');
    expect(controller.title.value, 'Example');
    expect(controller.progress.value, 0.75);
  }, skip: skip);

  test('closing the webview disposes the compositor', () async {
    final controller = await WebkitWaylandController.create();
    calls.clear();
    await send(webviewChannel, 'onWindowClose', <String, Object?>{'id': 21});
    await controller.onClose;
    await pumpEventQueue();
    expect(methods(), <String>['dispose']);
    expect(controller.viewController.isDisposed, isTrue);
  }, skip: skip);

  test('dispose closes the webview first', () async {
    final controller = await WebkitWaylandController.create();
    calls.clear();
    final disposed = controller.dispose(timeout: const Duration(seconds: 1));
    await pumpEventQueue();
    expect(methods(), <String>['close']);
    await send(webviewChannel, 'onWindowClose', <String, Object?>{'id': 21});
    await disposed;
    expect(methods(), <String>['close', 'dispose']);
  }, skip: skip);

  testWidgets('registering makes webkit_webview embed through the compositor', (
    WidgetTester tester,
  ) async {
    WebkitWaylandEmbedder.registerWith();
    expect(WebkitWindow.isEmbeddingAvailable, isTrue);
    final webview = (await tester.runAsync(
      () => WebkitWindow.createEmbedded(configuration: const WebkitConfiguration(title: 'x')),
    ))!;
    expect(webview, isA<WebkitWaylandController>());
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: WebkitView(webview: webview),
      ),
    );
    expect(find.byType(WaylandNativeView), findsOneWidget);
    expect(
      tester.widget<WaylandNativeView>(find.byType(WaylandNativeView)).controller,
      (webview as WebkitWaylandController).viewController,
    );
  }, skip: skip != null);
}
