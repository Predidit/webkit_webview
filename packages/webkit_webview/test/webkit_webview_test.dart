import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:webkit_webview/webkit_webview_platform_interface.dart';

class _FakeEmbedded extends Fake implements WebkitEmbeddedWebview {
  @override
  Widget buildView(BuildContext context) =>
      const Text('embedded', textDirection: TextDirection.ltr);
}

class _FakeEmbedder extends WebkitEmbedder {
  WebkitConfiguration? configuration;

  @override
  Future<WebkitEmbeddedWebview> create(WebkitConfiguration configuration) async {
    this.configuration = configuration;
    return _FakeEmbedded();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('webkit_webview');
  final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final calls = <MethodCall>[];
  var nextId = 1;
  Object? Function(MethodCall call)? answer;

  setUp(() {
    calls.clear();
    answer = null;
    // A fresh platform per test, so ids and open views do not leak between tests.
    WebkitWebviewPlatform.instance = MethodChannelWebkitWebview();
    messenger.setMockMethodCallHandler(channel, (MethodCall call) async {
      calls.add(call);
      if (answer != null) return answer!(call);
      if (call.method == 'create') return nextId++;
      return null;
    });
  });

  tearDown(() {
    messenger.setMockMethodCallHandler(channel, null);
    WebkitEmbedder.instance = null;
  });

  Future<void> sendEvent(String method, Map<String, Object?> args) async {
    await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall(method, args)),
      (_) {},
    );
  }

  Map<Object?, Object?> argsOf(MethodCall call) => call.arguments as Map<Object?, Object?>;

  test('create sends the whole configuration', () async {
    await WebkitWindow.create(
      configuration: const WebkitConfiguration(
        windowWidth: 640,
        windowHeight: 480,
        title: 'Title',
        userScripts: <WebkitUserScript>[
          WebkitUserScript(
            source: 'a()',
            injectionTime: WebkitUserScriptInjectionTime.documentStart,
          ),
          WebkitUserScript(source: 'b()', forAllFrames: false),
        ],
        proxy: WebkitProxy(host: '127.0.0.1', port: 7890),
        userAgent: 'CustomAgent/1.0',
        incognito: true,
      ),
    );
    final create = calls.single;
    expect(create.method, 'create');
    expect(argsOf(create), <String, Object?>{
      'windowWidth': 640,
      'windowHeight': 480,
      'title': 'Title',
      'userScripts': <Object?>[
        <String, Object?>{'source': 'a()', 'injectionTime': 0, 'forAllFrames': true},
        <String, Object?>{'source': 'b()', 'injectionTime': 1, 'forAllFrames': false},
      ],
      'headless': false,
      'proxy': <String, Object?>{'host': '127.0.0.1', 'port': 7890},
      'autoplayPolicy': null,
      'muted': false,
      'userAgent': 'CustomAgent/1.0',
      'incognito': true,
    });
  });

  test('headless webviews autoplay and are muted unless configured otherwise', () async {
    await WebkitWindow.create(configuration: const WebkitConfiguration(headless: true));
    await WebkitWindow.create(
      configuration: const WebkitConfiguration(
        headless: true,
        muted: false,
        autoplayPolicy: WebkitAutoplayPolicy.allowWithoutSound,
      ),
    );
    await WebkitWindow.create(
      configuration: const WebkitConfiguration(autoplayPolicy: WebkitAutoplayPolicy.deny),
    );
    expect(argsOf(calls[0])['autoplayPolicy'], 'allow');
    expect(argsOf(calls[0])['muted'], isTrue);
    expect(argsOf(calls[1])['autoplayPolicy'], 'allowWithoutSound');
    expect(argsOf(calls[1])['muted'], isFalse);
    expect(argsOf(calls[2])['autoplayPolicy'], 'deny');
    expect(argsOf(calls[2])['muted'], isFalse);
  });

  test('methods address the webview by its id', () async {
    final webview = await WebkitWindow.create();
    final id = nextId - 1;
    calls.clear();
    answer = (MethodCall call) => call.method == 'evaluateJavaScript' ? '"ok"' : null;

    webview.launch('https://example.com');
    webview.loadHtml('<p>hi</p>');
    webview.loadHtml('<a href="/next">next</a>', baseUrl: 'https://example.com/');
    webview.addScriptToExecuteOnDocumentCreated('x()');
    await webview.setApplicationNameForUserAgent(' Test/1');
    await webview.setUserAgent('CustomAgent/2.0');
    await webview.setUserAgent(null);
    await webview.back();
    await webview.forward();
    await webview.reload();
    await webview.stop();
    expect(await webview.evaluateJavaScript('1 + 1'), '"ok"');
    await webview.clearCookies();
    await webview.clearWebsiteData();
    webview.close();
    await pumpEventQueue();

    expect(calls.map((MethodCall c) => c.method), <String>[
      'launch',
      'loadHtml',
      'loadHtml',
      'addScriptToExecuteOnDocumentCreated',
      'setApplicationNameForUserAgent',
      'setUserAgent',
      'setUserAgent',
      'back',
      'forward',
      'reload',
      'stop',
      'evaluateJavaScript',
      'clearCookies',
      'clearWebsiteData',
      'close',
    ]);
    for (final call in calls) {
      expect(argsOf(call)['viewId'], id);
    }
    expect(argsOf(calls[0])['url'], 'https://example.com');
    expect(argsOf(calls[1])['html'], '<p>hi</p>');
    expect(argsOf(calls[1])['baseUrl'], isNull);
    expect(argsOf(calls[2])['html'], '<a href="/next">next</a>');
    expect(argsOf(calls[2])['baseUrl'], 'https://example.com/');
    expect(argsOf(calls[3])['javaScript'], 'x()');
    expect(argsOf(calls[4])['applicationName'], ' Test/1');
    expect(argsOf(calls[5])['userAgent'], 'CustomAgent/2.0');
    expect(argsOf(calls[6])['userAgent'], isNull);
    expect(argsOf(calls[11])['javaScriptString'], '1 + 1');
  });

  test('cookies are parsed', () async {
    final webview = await WebkitWindow.create();
    answer = (MethodCall call) => <Object?>[
      <String, Object?>{
        'name': 'a',
        'value': '1',
        'domain': '.example.com',
        'path': '/',
        'expires': 1700000000.0,
        'secure': true,
        'httpOnly': false,
        'sessionOnly': false,
      },
      <String, Object?>{
        'name': 'b',
        'value': '2',
        'domain': 'example.com',
        'path': '/x',
        'secure': false,
        'httpOnly': true,
        'sessionOnly': true,
      },
    ];
    final cookies = await webview.getAllCookies();
    expect(cookies, hasLength(2));
    expect(cookies[0].name, 'a');
    expect(cookies[0].expires, DateTime.fromMillisecondsSinceEpoch(1700000000000));
    expect(cookies[0].secure, isTrue);
    expect(cookies[1].expires, isNull);
    expect(cookies[1].httpOnly, isTrue);
    expect(cookies[1].sessionOnly, isTrue);
    expect(cookies[1].toJson()['path'], '/x');
  });

  test('events reach the webview they are addressed to', () async {
    final first = await WebkitWindow.create();
    final second = await WebkitWindow.create();
    final firstId = nextId - 2;
    final history = <List<bool>>[];
    final urls = <String>[];
    final messages = <String>[];
    final reasons = <WebkitProcessTerminationReason>[];
    first.setOnHistoryChangedCallback(
      (bool back, bool forward) => history.add(<bool>[back, forward]),
    );
    first.setOnUrlRequestCallback((String url) {
      urls.add(url);
      return true;
    });
    void onMessage(String message) => messages.add(message);
    first.addOnWebMessageReceivedCallback(onMessage);
    first.setOnWebProcessTerminatedCallback(reasons.add);

    await sendEvent('onNavigationStarted', <String, Object?>{'id': firstId});
    expect(first.isNavigating.value, isTrue);
    expect(second.isNavigating.value, isFalse);
    expect(first.url.value, isNull);
    expect(first.title.value, '');
    expect(first.progress.value, 0.0);
    await sendEvent('onUrlChanged', <String, Object?>{'id': firstId, 'url': 'https://a.test/'});
    await sendEvent('onTitleChanged', <String, Object?>{'id': firstId, 'title': 'Page A'});
    await sendEvent('onProgressChanged', <String, Object?>{'id': firstId, 'progress': 0.5});
    expect(first.url.value, 'https://a.test/');
    expect(first.title.value, 'Page A');
    expect(first.progress.value, 0.5);
    expect(second.url.value, isNull);
    expect(second.title.value, '');
    expect(second.progress.value, 0.0);
    await sendEvent('onTitleChanged', <String, Object?>{'id': firstId, 'title': ''});
    expect(first.title.value, '');
    await sendEvent('onHistoryChanged', <String, Object?>{
      'id': firstId,
      'canGoBack': true,
      'canGoForward': false,
    });
    await sendEvent('onUrlRequested', <String, Object?>{'id': firstId, 'url': 'https://a.test/'});
    await sendEvent('onJavascriptWebMessageReceived', <String, Object?>{
      'id': firstId,
      'message': 'hello',
    });
    first.removeOnWebMessageReceivedCallback(onMessage);
    await sendEvent('onJavascriptWebMessageReceived', <String, Object?>{
      'id': firstId,
      'message': 'ignored',
    });
    await sendEvent('onNavigationCompleted', <String, Object?>{'id': firstId});
    expect(first.isNavigating.value, isFalse);
    expect(first.progress.value, 1.0);
    await sendEvent('onNavigationStarted', <String, Object?>{'id': firstId});
    await sendEvent('onWebProcessTerminated', <String, Object?>{
      'id': firstId,
      'reason': 'exceededMemoryLimit',
    });
    expect(first.isNavigating.value, isFalse);

    expect(history, <List<bool>>[
      <bool>[true, false],
    ]);
    expect(urls, <String>['https://a.test/']);
    expect(messages, <String>['hello']);
    expect(reasons, <WebkitProcessTerminationReason>[
      WebkitProcessTerminationReason.exceededMemoryLimit,
    ]);

    var closed = false;
    unawaited(first.onClose.then((_) => closed = true));
    await sendEvent('onWindowClose', <String, Object?>{'id': firstId});
    await pumpEventQueue();
    expect(closed, isTrue);
    // Events after the close, and for unknown ids, are dropped.
    await sendEvent('onNavigationStarted', <String, Object?>{'id': firstId});
    await sendEvent('onNavigationStarted', <String, Object?>{'id': 999});
    expect(first.isNavigating.value, isFalse);

    // Closing a closed webview does nothing.
    calls.clear();
    first.close();
    expect(calls, isEmpty);
  });

  test('navigation request callback decides asynchronously and handles errors', () async {
    final webview = await WebkitWindow.create();
    final id = nextId - 1;
    calls.clear();

    final seen = <WebkitNavigationRequest>[];
    final completer = Completer<bool>();
    var first = true;
    FutureOr<bool> decide(WebkitNavigationRequest request) {
      seen.add(request);
      if (first) {
        first = false;
        return completer.future;
      }
      return request.url.startsWith('https://allow.test');
    }

    webview.setOnNavigationRequestCallback(decide);
    // Replacing a non-null callback does not resend enablement.
    webview.setOnNavigationRequestCallback(decide);
    await pumpEventQueue();
    expect(calls.map((MethodCall c) => c.method), <String>['setNavigationRequestEnabled']);
    expect(argsOf(calls.single), <String, Object?>{'viewId': id, 'enabled': true});
    calls.clear();

    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 10,
      'url': 'https://async.test/',
      'isUserGesture': true,
      'isNewWindow': false,
    });
    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 11,
      'url': 'https://block.test/',
      'isUserGesture': false,
      'isNewWindow': true,
    });
    await pumpEventQueue();
    // Only request 11 completed so far; request 10 is still waiting on completer.
    expect(calls.map((MethodCall c) => c.method), <String>['completeNavigationRequest']);
    expect(argsOf(calls.single), <String, Object?>{'viewId': id, 'requestId': 11, 'allow': false});

    completer.complete(true);
    await pumpEventQueue();
    expect(argsOf(calls.last), <String, Object?>{'viewId': id, 'requestId': 10, 'allow': true});

    expect(seen.map((WebkitNavigationRequest r) => r.url), <String>[
      'https://async.test/',
      'https://block.test/',
    ]);
    expect(seen[0].isUserGesture, isTrue);
    expect(seen[0].isNewWindow, isFalse);
    expect(seen[1].isUserGesture, isFalse);
    expect(seen[1].isNewWindow, isTrue);

    // Throwing (sync or async) cancels the navigation rather than letting it through.
    calls.clear();
    final reported = <FlutterErrorDetails>[];
    final previousOnError = FlutterError.onError;
    FlutterError.onError = reported.add;
    try {
      webview.setOnNavigationRequestCallback((_) => throw StateError('boom'));
      await sendEvent('onNavigationRequest', <String, Object?>{
        'id': id,
        'requestId': 12,
        'url': 'https://error.test/',
        'isUserGesture': false,
        'isNewWindow': false,
      });
      await pumpEventQueue();

      webview.setOnNavigationRequestCallback((_) async => throw StateError('async boom'));
      await sendEvent('onNavigationRequest', <String, Object?>{
        'id': id,
        'requestId': 15,
        'url': 'https://async-error.test/',
        'isUserGesture': false,
        'isNewWindow': false,
      });
      await pumpEventQueue();
    } finally {
      FlutterError.onError = previousOnError;
    }
    expect(reported, hasLength(2));
    expect(argsOf(calls[0]), <String, Object?>{'viewId': id, 'requestId': 12, 'allow': false});
    expect(argsOf(calls[1]), <String, Object?>{'viewId': id, 'requestId': 15, 'allow': false});

    // Clearing the callback disables interception and falls back to WebKit's default policy for
    // requests that arrive afterwards.
    calls.clear();
    webview.setOnNavigationRequestCallback(null);
    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 13,
      'url': 'https://after-clear.test/',
      'isUserGesture': false,
      'isNewWindow': false,
    });
    await pumpEventQueue();
    expect(calls.map((MethodCall c) => c.method), <String>[
      'setNavigationRequestEnabled',
      'completeNavigationRequest',
    ]);
    expect(argsOf(calls[0]), <String, Object?>{'viewId': id, 'enabled': false});
    expect(argsOf(calls[1]), <String, Object?>{'viewId': id, 'requestId': 13, 'useDefault': true});

    // A callback that clears itself still resolves the current request with its return value.
    calls.clear();
    webview.setOnNavigationRequestCallback((WebkitNavigationRequest request) {
      webview.setOnNavigationRequestCallback(null);
      return false;
    });
    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 14,
      'url': 'https://oneshot.test/',
      'isUserGesture': false,
      'isNewWindow': false,
    });
    await pumpEventQueue();
    expect(calls.map((MethodCall c) => c.method), <String>[
      'setNavigationRequestEnabled',
      'setNavigationRequestEnabled',
      'completeNavigationRequest',
    ]);
    expect(argsOf(calls[0]), <String, Object?>{'viewId': id, 'enabled': true});
    expect(argsOf(calls[1]), <String, Object?>{'viewId': id, 'enabled': false});
    expect(argsOf(calls[2]), <String, Object?>{'viewId': id, 'requestId': 14, 'allow': false});

    // Replacing callback A with B while A is pending lets A finish with its own decision while
    // new requests go to B.
    calls.clear();
    final pendingA = Completer<bool>();
    final seenB = <String>[];
    webview.setOnNavigationRequestCallback((_) => pendingA.future);
    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 16,
      'url': 'https://a.test/',
      'isUserGesture': false,
      'isNewWindow': false,
    });
    webview.setOnNavigationRequestCallback((WebkitNavigationRequest r) {
      seenB.add(r.url);
      return true;
    });
    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 17,
      'url': 'https://b.test/',
      'isUserGesture': false,
      'isNewWindow': false,
    });
    pendingA.complete(false);
    await pumpEventQueue();
    expect(seenB, <String>['https://b.test/']);
    expect(argsOf(calls[0]), <String, Object?>{'viewId': id, 'enabled': true});
    expect(argsOf(calls[1]), <String, Object?>{'viewId': id, 'requestId': 17, 'allow': true});
    expect(argsOf(calls[2]), <String, Object?>{'viewId': id, 'requestId': 16, 'allow': false});

    // Closing while a callback is pending suppresses the late reply.
    calls.clear();
    final pendingClose = Completer<bool>();
    webview.setOnNavigationRequestCallback((_) => pendingClose.future);
    await sendEvent('onNavigationRequest', <String, Object?>{
      'id': id,
      'requestId': 18,
      'url': 'https://closing.test/',
      'isUserGesture': false,
      'isNewWindow': false,
    });
    await sendEvent('onWindowClose', <String, Object?>{'id': id});
    pendingClose.complete(true);
    await pumpEventQueue();
    expect(calls, isEmpty);
  });

  test('createHosted passes the host environment', () async {
    await WebkitWebviewPlatform.instance.createHosted(
      const WebkitConfiguration(title: 'embedded'),
      environment: <String, String>{'WAYLAND_DISPLAY': 'wnv-1'},
    );
    final args = argsOf(calls.single);
    expect(args['title'], 'embedded');
    expect(args['hostEnvironment'], <String, Object?>{'WAYLAND_DISPLAY': 'wnv-1'});
  });

  test('clearAll reaches the plugin', () async {
    await WebkitWindow.clearAll();
    await WebkitWindow.clearCookies();
    await WebkitWindow.clearWebsiteData();
    expect(calls.map((MethodCall c) => c.method), <String>[
      'clearAll',
      'clearCookies',
      'clearWebsiteData',
    ]);
    expect(calls[1].arguments, isNull);
    expect(calls[2].arguments, isNull);
  });

  test('embedding needs an embedder', () async {
    expect(WebkitWindow.isEmbeddingAvailable, isFalse);
    expect(() => WebkitWindow.createEmbedded(), throwsUnsupportedError);
  });

  testWidgets('a registered embedder creates and shows embedded webviews', (
    WidgetTester tester,
  ) async {
    final embedder = _FakeEmbedder();
    WebkitEmbedder.instance = embedder;
    expect(WebkitWindow.isEmbeddingAvailable, isTrue);
    final webview = await WebkitWindow.createEmbedded(
      configuration: const WebkitConfiguration(title: 'inside'),
    );
    expect(embedder.configuration!.title, 'inside');
    await tester.pumpWidget(WebkitView(webview: webview));
    expect(find.text('embedded'), findsOneWidget);
  });

  test('isWebviewAvailable', () async {
    expect(await WebkitWindow.isWebviewAvailable(), isTrue);
    expect(kIsWeb, isFalse);
  });
}
