import 'package:flutter/material.dart';

/// Opens a menu where the other mouse button was clicked. The items are built
/// only then.
class ContextMenu extends StatefulWidget {
  const ContextMenu({super.key, required this.items, required this.child, this.byClick = true, this.onClose});

  final List<Widget> Function() items;
  final Widget child;

  /// Whether a click opens it. Otherwise only [ContextMenuState.open] does.
  final bool byClick;
  final VoidCallback? onClose;

  @override
  State<ContextMenu> createState() => ContextMenuState();
}

class ContextMenuState extends State<ContextMenu> {
  final _menu = MenuController();
  List<Widget> _items = const [];

  Offset _at = Offset.zero;

  /// Opens the menu at a place within this widget.
  void open(Offset at) {
    setState(() {
      _items = widget.items();
      _at = at;
    });
    // The anchor has to be in its new place first.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _menu.open();
    });
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.passthrough,
    children: [
      GestureDetector(
        behavior: HitTestBehavior.translucent,
        onSecondaryTapDown: widget.byClick ? (d) => open(d.localPosition) : null,
        child: widget.child,
      ),
      // A click on the anchor counts as one on the menu, so it has no size.
      Positioned(
        left: _at.dx,
        top: _at.dy,
        width: 0,
        height: 0,
        child: MenuAnchor(
          controller: _menu,
          consumeOutsideTap: true,
          onClose: widget.onClose,
          menuChildren: _items,
          child: const SizedBox.shrink(),
        ),
      ),
    ],
  );
}
