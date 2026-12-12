import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:webkit_webview_wayland_view/webkit_webview_wayland_view.dart';

void main() {
  runApp(const BrowserApp());
}

class BrowserApp extends StatelessWidget {
  const BrowserApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'webkit_webview_wayland_view example',
      theme: ThemeData(colorSchemeSeed: Colors.indigo),
      home: const BrowserPage(),
    );
  }
}

class BrowserPage extends StatefulWidget {
  const BrowserPage({super.key, this.initialUrl = 'https://www.wikipedia.org'});

  final String initialUrl;

  @override
  State<BrowserPage> createState() => _BrowserPageState();
}

class _BrowserPageState extends State<BrowserPage> {
  late final TextEditingController _address = TextEditingController(text: widget.initialUrl);
  WebkitEmbeddedWebview? _webview;
  bool _canGoBack = false;
  bool _canGoForward = false;
  bool _showOverlay = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      // webkit_webview_wayland_view registered itself as the embedder when the app started.
      final webview = await WebkitWindow.createEmbedded(
        configuration: const WebkitConfiguration(title: 'Embedded page'),
      );
      if (!mounted) {
        webview.close();
        return;
      }
      webview
        ..setOnHistoryChangedCallback((bool back, bool forward) {
          if (mounted) {
            setState(() {
              _canGoBack = back;
              _canGoForward = forward;
            });
          }
        })
        ..setOnUrlRequestCallback((String url) {
          if (mounted) _address.text = url;
          return true;
        })
        ..launch(_address.text);
      unawaited(
        webview.onClose.then((_) {
          if (mounted) setState(() => _webview = null);
        }),
      );
      setState(() => _webview = webview);
    } catch (error) {
      setState(() => _error = '$error');
    }
  }

  @override
  void dispose() {
    _webview?.close();
    _address.dispose();
    super.dispose();
  }

  void _go() {
    var url = _address.text.trim();
    if (!url.contains('://')) url = 'https://$url';
    _webview?.launch(url);
  }

  @override
  Widget build(BuildContext context) {
    final webview = _webview;
    if (webview == null) {
      return Scaffold(
        body: Center(child: _error != null ? Text(_error!) : const CircularProgressIndicator()),
      );
    }
    return ValueListenableBuilder<bool>(
      valueListenable: webview.isFullscreen,
      builder: (BuildContext context, bool fullscreen, Widget? page) {
        // A page in fullscreen (a video player, say) gets the whole window.
        return Scaffold(
          appBar: fullscreen
              ? null
              : AppBar(
                  titleSpacing: 8,
                  title: Row(
                    children: <Widget>[
                      IconButton(
                        tooltip: 'Back',
                        icon: const Icon(Icons.arrow_back),
                        onPressed: _canGoBack ? webview.back : null,
                      ),
                      IconButton(
                        tooltip: 'Forward',
                        icon: const Icon(Icons.arrow_forward),
                        onPressed: _canGoForward ? webview.forward : null,
                      ),
                      ValueListenableBuilder<bool>(
                        valueListenable: webview.isNavigating,
                        builder: (BuildContext context, bool loading, Widget? _) => IconButton(
                          tooltip: loading ? 'Stop' : 'Reload',
                          icon: Icon(loading ? Icons.close : Icons.refresh),
                          onPressed: loading ? webview.stop : webview.reload,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: TextField(
                          controller: _address,
                          onSubmitted: (_) => _go(),
                          decoration: const InputDecoration(
                            isDense: true,
                            border: OutlineInputBorder(),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: 'Flutter overlay',
                        icon: const Icon(Icons.layers),
                        onPressed: () => setState(() => _showOverlay = !_showOverlay),
                      ),
                    ],
                  ),
                ),
          body: page,
        );
      },
      child: Stack(
        children: <Widget>[
          Positioned.fill(child: WebkitView(webview: webview)),
          if (_showOverlay)
            const Positioned(
              right: 16,
              bottom: 16,
              child: Card(
                child: Padding(
                  padding: EdgeInsets.all(12),
                  child: Text('A Flutter widget drawn over the page'),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
