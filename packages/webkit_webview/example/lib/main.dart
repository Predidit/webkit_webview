import 'dart:async';
import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:webkit_webview/webkit_webview.dart';

import 'capture_scripts.dart';
import 'test_site.dart';

void main() {
  runApp(const ExampleApp());
}

class ExampleApp extends StatelessWidget {
  const ExampleApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'webkit_webview example',
      theme: ThemeData(colorSchemeSeed: Colors.teal),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatefulWidget {
  const HomePage({super.key});

  @override
  State<HomePage> createState() => _HomePageState();
}

class _HomePageState extends State<HomePage> {
  final TextEditingController _url = TextEditingController(text: 'https://www.wikipedia.org');
  final List<String> _log = <String>[];
  final List<CapturedSource> _captured = <CapturedSource>[];
  WebkitWebview? _headless;
  TestSite? _site;
  Timer? _reportTimer;
  String _report = '';

  @override
  void dispose() {
    _reportTimer?.cancel();
    _headless?.close();
    _site?.close();
    _url.dispose();
    super.dispose();
  }

  void _addLog(String line) {
    if (!mounted) return;
    setState(() => _log.insert(0, line));
  }

  Future<void> _openWindow() async {
    final webview = await WebkitWindow.create(
      configuration: WebkitConfiguration(title: 'webkit_webview: ${_url.text}'),
    );
    webview
      ..setOnUrlRequestCallback((String url) {
        _addLog('window navigates to $url');
        return true;
      })
      ..launch(_url.text);
    unawaited(webview.onClose.then((_) => _addLog('window closed')));
  }

  /// Loads [url] headless with [kCaptureScripts] and lists what they find.
  Future<void> _capture(Uri url) async {
    await _stopCapture();
    final webview = await WebkitWindow.create(
      configuration: const WebkitConfiguration(headless: true, userScripts: kCaptureScripts),
    );
    _headless = webview;
    setState(() {
      _captured.clear();
      _report = '';
    });
    webview
      ..addOnWebMessageReceivedCallback((String message) {
        final source = CapturedSource.parse(message);
        if (source != null && !_captured.contains(source) && mounted) {
          setState(() => _captured.add(source));
        }
      })
      ..setOnWebProcessTerminatedCallback(
        (WebkitProcessTerminationReason reason) =>
            _addLog('web process terminated: ${reason.name}'),
      )
      ..launch(url.toString());
    _addLog('headless: loading $url');
    if (url.path == '/player.html') {
      _reportTimer = Timer.periodic(const Duration(seconds: 1), (_) async {
        final json = await webview.evaluateJavaScript('window.report && window.report()');
        if (json == null || json == 'null' || !mounted) return;
        setState(() => _report = const JsonEncoder.withIndent('  ').convert(jsonDecode(json)));
      });
    }
  }

  Future<void> _captureTestSite() async {
    _site ??= await TestSite.start();
    await _capture(_site!.url('/player.html'));
  }

  Future<void> _stopCapture() async {
    _reportTimer?.cancel();
    _reportTimer = null;
    final webview = _headless;
    _headless = null;
    if (webview != null) {
      webview.close();
      await webview.onClose;
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('webkit_webview')),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            TextField(
              controller: _url,
              decoration: const InputDecoration(labelText: 'URL'),
            ),
            const SizedBox(height: 12),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: <Widget>[
                FilledButton(onPressed: _openWindow, child: const Text('Open in a window')),
                FilledButton.tonal(
                  onPressed: () => _capture(Uri.parse(_url.text)),
                  child: const Text('Capture media headless'),
                ),
                FilledButton.tonal(
                  onPressed: _captureTestSite,
                  child: const Text('Capture the local test site'),
                ),
                OutlinedButton(
                  onPressed: () async {
                    await _stopCapture();
                    await WebkitWindow.clearAll();
                    _addLog('closed all webviews and cleared website data');
                  },
                  child: const Text('Clear all'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: <Widget>[
                  Expanded(
                    child: _Panel(
                      title: 'Captured sources',
                      children: <Widget>[
                        for (final source in _captured) SelectableText(source.toString()),
                      ],
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: _Panel(
                      title: 'Page report / log',
                      children: <Widget>[
                        if (_report.isNotEmpty) SelectableText(_report),
                        for (final line in _log) Text(line),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Panel extends StatelessWidget {
  const _Panel({required this.title, required this.children});

  final String title;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 8),
            Expanded(child: ListView(children: children)),
          ],
        ),
      ),
    );
  }
}
