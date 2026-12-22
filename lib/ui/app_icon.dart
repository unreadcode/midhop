import 'dart:async';

import 'package:flutter/material.dart';

import 'palette.dart';
import 'window.dart';

/// The icon of a program, or that of a plain executable if it has none.
class AppIcon extends StatefulWidget {
  const AppIcon(this.path, {super.key, this.size = 16});

  /// The application bundle or the executable. May be empty.
  final String path;
  final double size;

  @override
  State<AppIcon> createState() => _AppIconState();
}

class _AppIconState extends State<AppIcon> {
  // There are only as many as programs that made requests.
  static final _known = <String, ImageProvider?>{};
  static final _asked = <String, Future<void>>{};

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void didUpdateWidget(AppIcon old) {
    super.didUpdateWidget(old);
    if (old.path != widget.path) _load();
  }

  void _load() {
    final path = widget.path;
    if (path.isEmpty || _known.containsKey(path)) return;
    final asked = _asked[path] ??= programIcon(path).then((png) {
      _known[path] = png == null ? null : MemoryImage(png);
      unawaited(_asked.remove(path));
    });
    unawaited(
      asked.then((_) {
        if (mounted && widget.path == path) setState(() {});
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final image = _known[widget.path];
    final plain = CustomPaint(size: Size.square(widget.size), painter: _Executable(Palette.of(context)));
    return ExcludeSemantics(
      child: SizedBox.square(
        dimension: widget.size,
        child: image == null
            ? plain
            : Image(
                image: image,
                gaplessPlayback: true,
                filterQuality: FilterQuality.medium,
                errorBuilder: (_, _, _) => plain,
              ),
      ),
    );
  }
}

/// A terminal with a prompt.
class _Executable extends CustomPainter {
  const _Executable(this.p);
  final Palette p;

  @override
  void paint(Canvas canvas, Size size) {
    final u = size.width / 16;
    canvas.drawRRect(RRect.fromLTRBR(u, 2 * u, 15 * u, 14 * u, Radius.circular(3 * u)), Paint()..color = p.executable);
    final pen = Paint()
      ..color = p.onExecutable
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.3 * u
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    canvas
      ..drawPath(
        Path()
          ..moveTo(4 * u, 5.8 * u)
          ..lineTo(6.4 * u, 8 * u)
          ..lineTo(4 * u, 10.2 * u),
        pen,
      )
      ..drawLine(Offset(8.4 * u, 10.4 * u), Offset(11.8 * u, 10.4 * u), pen);
  }

  @override
  bool shouldRepaint(_Executable old) => old.p != p;
}
