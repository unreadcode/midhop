import 'dart:math';

import 'package:flutter/foundation.dart' hide Summary;
import 'package:flutter/material.dart';

import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/timeline.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';

/// When a request ran, next to those in the other rows. A new [axis] only
/// paints it again, so that scrolling does not build every row.
class TimelineBar extends StatelessWidget {
  const TimelineBar({super.key, required this.record, required this.axis, required this.selected});

  final Summary record;
  final ValueListenable<Timeline> axis;
  final bool selected;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), t = AppLocalizations.of(context), r = record;
    final answered = r.firstByte > Duration.zero;
    final bar = CustomPaint(
      size: Size.infinite,
      painter: BarPainter(
        record: r,
        axis: axis,
        waiting: selected ? p.faintOnSelection.withValues(alpha: .6) : p.edge,
        receiving: r.done ? (selected ? p.onSelection : p.faint) : p.accent,
        pause: selected ? p.faintOnSelection.withValues(alpha: .4) : p.line,
      ),
    );
    if (r.start <= 0 || r.kind == 'event') return bar;
    return Tooltip(
      message: [
        '${t.started} ${formatClock(DateTime.fromMillisecondsSinceEpoch(r.start))}',
        if (answered) '${t.waited} ${formatTime(r.firstByte)}',
        if (answered && r.done) '${t.receivedIn} ${formatTime(r.duration - r.firstByte)}',
        r.done ? '${t.totalTime} ${formatTime(r.duration)}' : t.receiving,
      ].join('\n'),
      child: bar,
    );
  }
}

class BarPainter extends CustomPainter {
  BarPainter({
    required this.record,
    required this.axis,
    required this.waiting,
    required this.receiving,
    required this.pause,
  }) : super(repaint: axis);

  final Summary record;
  final ValueListenable<Timeline> axis;
  final Color waiting, receiving, pause;

  @override
  void paint(Canvas canvas, Size size) {
    final now = axis.value, paint = Paint();
    // Dots in every row make a line down the list.
    paint.color = pause;
    for (final x in now.pauses) {
      for (var y = 2.0; y < size.height; y += 4) {
        canvas.drawRect(Rect.fromLTWH((x * size.width).roundToDouble(), y, 1, 2), paint);
      }
    }
    final bar = now.bar(record);
    if (bar == null) return;
    // Even the shortest one can be seen.
    final left = min(bar.start * size.width, size.width - 2);
    final right = max(bar.end * size.width, left + 2);
    final middle = (bar.answer * size.width).clamp(left, right);
    final top = (size.height / 2).floorToDouble() - 4;
    canvas
      ..save()
      ..clipRRect(RRect.fromLTRBR(left, top, right, top + 8, const Radius.circular(2)))
      ..drawRect(Rect.fromLTRB(left, top, middle, top + 8), paint..color = waiting)
      ..drawRect(Rect.fromLTRB(middle, top, right, top + 8), paint..color = receiving)
      ..restore();
  }

  @override
  bool shouldRepaint(BarPainter old) =>
      record != old.record ||
      axis != old.axis ||
      waiting != old.waiting ||
      receiving != old.receiving ||
      pause != old.pause;
}
