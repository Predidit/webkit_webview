import 'package:flutter/widgets.dart';
import 'package:wayland_native_view/wayland_native_view.dart';

import 'controller.dart';

/// Shows a [WebkitWaylandController]'s page. The page is laid out at this widget's size.
///
/// Input reaches the page while the widget allows it (see [WaylandNativeView] for the switches);
/// keyboard input needs focus, which a click on the page gives by default.
class WebkitWaylandView extends StatelessWidget {
  const WebkitWaylandView({
    super.key,
    required this.controller,
    this.inputPassthrough = true,
    this.pointerPassthrough = true,
    this.keyboardPassthrough = true,
    this.focusNode,
    this.autofocus = false,
    this.requestFocusOnPointerDown = true,
    this.keyFilter,
    this.filterQuality = FilterQuality.low,
  });

  final WebkitWaylandController controller;

  /// Input requires both this switch and the view controller's (`setInputPassthrough`).
  final bool inputPassthrough;

  /// Mouse, scroll, trackpad and touch input; when off, widgets beneath receive it.
  final bool pointerPassthrough;

  /// Key events while the view has focus.
  final bool keyboardPassthrough;

  final FocusNode? focusNode;
  final bool autofocus;
  final bool requestFocusOnPointerDown;

  /// Decides per key whether it goes to the page or stays in Flutter (for app shortcuts).
  final WaylandKeyFilter? keyFilter;

  /// Used only if the page's texture ends up scaled.
  final FilterQuality filterQuality;

  @override
  Widget build(BuildContext context) {
    return WaylandNativeView(
      controller: controller.viewController,
      inputPassthrough: inputPassthrough,
      pointerPassthrough: pointerPassthrough,
      keyboardPassthrough: keyboardPassthrough,
      focusNode: focusNode,
      autofocus: autofocus,
      requestFocusOnPointerDown: requestFocusOnPointerDown,
      keyFilter: keyFilter,
      filterQuality: filterQuality,
    );
  }
}
