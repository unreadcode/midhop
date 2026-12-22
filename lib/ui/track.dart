import 'dart:math';

import 'package:flutter/material.dart';

import 'palette.dart';

Color signalColor(Palette p, {required int status, required bool failed, required bool done}) {
  if (failed || status >= 500) return p.danger;
  if (status >= 400) return p.warning;
  if (!done) return p.accent;
  if (status >= 200 && status < 300) return p.success;
  return p.faint;
}

/// Where a request spent its time. The length grows with the logarithm of the
/// total, so 5 ms and 5 s both fit; within it, the thin part is the share of
/// waiting and the thick part the share of receiving.
class Track extends StatelessWidget {
  const Track({super.key, required this.wait, required this.total, required this.color, required this.running});

  final Duration wait, total;
  final Color color;
  final bool running;

  @override
  Widget build(BuildContext context) =>
      CustomPaint(size: const Size(double.infinity, 12), painter: _TrackPainter(this, Palette.of(context).line));
}

class _TrackPainter extends CustomPainter {
  _TrackPainter(this.t, this.bed);
  final Track t;
  final Color bed;

  @override
  void paint(Canvas canvas, Size size) {
    final y = size.height / 2;
    canvas.drawLine(Offset(0, y), Offset(size.width, y), Paint()..color = bed);
    final ms = t.total.inMicroseconds / 1000;
    final length = max(4.0, min(1, log(1 + ms) / log(1 + 60000)) * size.width);
    // Before the first byte, everything so far was waiting.
    final waited = t.wait == Duration.zero || ms == 0 ? 1.0 : min(1.0, t.wait.inMicroseconds / 1000 / ms);
    final change = length * waited;
    final paint = Paint()..color = t.color;
    canvas.drawRect(Rect.fromLTRB(0, y - 1, change, y + 1), paint);
    if (length > change) canvas.drawRect(Rect.fromLTRB(change, y - 4, length, y + 4), paint);
    if (t.running) {
      canvas.drawCircle(Offset(min(length + 5, size.width - 3), y), 3, paint);
    }
  }

  @override
  bool shouldRepaint(_TrackPainter old) =>
      old.t.total != t.total ||
      old.t.wait != t.wait ||
      old.t.color != t.color ||
      old.t.running != t.running ||
      old.bed != bed;
}
