import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'palette.dart';

/// One of the areas that lie on the frame.
class Panel extends StatelessWidget {
  const Panel({super.key, this.head, required this.child});

  final Widget? head;
  final Widget child;

  @override
  Widget build(BuildContext context) => ClipRRect(
    borderRadius: Sizes.panel,
    child: ColoredBox(
      color: Palette.of(context).sheet,
      child: head == null
          ? child
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                head!,
                Expanded(child: child),
              ],
            ),
    ),
  );
}

/// Names a panel or holds its tabs, with buttons at the end.
class PanelHead extends StatelessWidget {
  const PanelHead({super.key, this.title = '', this.start, this.tools = const []});

  final String title;

  /// Follows the title. Both scroll if there is no room.
  final Widget? start;
  final List<Widget> tools;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      height: Sizes.head,
      padding: EdgeInsets.only(left: title.isEmpty ? 7 : 12, right: 5),
      decoration: BoxDecoration(
        color: p.band,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: _Sideways(
              child: Row(
                children: [
                  if (title.isNotEmpty) Text(title, style: Type.strong),
                  if (title.isNotEmpty && start != null) const SizedBox(width: 8),
                  ?start,
                ],
              ),
            ),
          ),
          ...tools,
        ],
      ),
    );
  }
}

/// Scrolls to the side, with the wheel of a mouse as well.
class _Sideways extends StatefulWidget {
  const _Sideways({required this.child});

  final Widget child;

  @override
  State<_Sideways> createState() => _SidewaysState();
}

class _SidewaysState extends State<_Sideways> {
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    onPointerSignal: (e) {
      if (e is! PointerScrollEvent || e.scrollDelta.dx != 0 || !_scroll.hasClients) return;
      final pos = _scroll.position;
      _scroll.jumpTo((pos.pixels + e.scrollDelta.dy).clamp(0, pos.maxScrollExtent));
    },
    child: SingleChildScrollView(controller: _scroll, scrollDirection: Axis.horizontal, child: widget.child),
  );
}

/// The space between two panels, which can be dragged.
class Gutter extends StatelessWidget {
  const Gutter({super.key, required this.onDrag, this.axis = Axis.horizontal});

  final ValueChanged<double> onDrag;
  final Axis axis;

  @override
  Widget build(BuildContext context) {
    final across = axis == Axis.horizontal;
    return MouseRegion(
      cursor: across ? SystemMouseCursors.resizeColumn : SystemMouseCursors.resizeRow,
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onHorizontalDragUpdate: across ? (d) => onDrag(d.delta.dx) : null,
        onVerticalDragUpdate: across ? null : (d) => onDrag(d.delta.dy),
        child: SizedBox(width: across ? Sizes.gap : null, height: across ? null : Sizes.gap),
      ),
    );
  }
}

/// A click target in the colour of a panel, for the bar at the top.
class BarButton extends StatelessWidget {
  const BarButton({
    super.key,
    required this.tooltip,
    required this.icon,
    this.label = '',
    required this.onTap,
    this.color,
  });

  final String tooltip, label;
  final IconData icon;
  final VoidCallback? onTap;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), ink = onTap == null ? p.faint : color ?? p.ink;
    return Tooltip(
      message: tooltip,
      child: Semantics(
        button: true,
        child: Material(
          color: p.sheet,
          borderRadius: Sizes.radius,
          child: InkWell(
            onTap: onTap,
            hoverColor: p.hover,
            borderRadius: Sizes.radius,
            mouseCursor: SystemMouseCursors.basic,
            child: Container(
              height: Sizes.control,
              constraints: const BoxConstraints(minWidth: 32),
              padding: EdgeInsets.symmetric(horizontal: label.isEmpty ? 0 : 11),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(icon, size: 14, color: ink),
                  if (label.isNotEmpty) ...[const SizedBox(width: 7), Text(label, style: TextStyle(color: ink))],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
