import 'dart:math';

import 'package:flutter/foundation.dart' hide Summary;

import 'models.dart';

/// Where a request is on a [Timeline]: it starts, its answer starts, and it
/// ends, each from 0 to 1. If it needed a new connection, [setup] has where the
/// name was asked for, connecting began, TLS began, and that ended.
typedef Bar = ({double start, double answer, double end, List<double> setup});

/// Puts requests on one axis of time. Pauses in which nothing happened are
/// shortened, or a minute without requests would leave nothing of the rest.
class Timeline {
  Timeline._(this._records, this._pieces, this.pauses);

  factory Timeline.of(List<Summary> records) {
    final shown = [
      for (final r in records)
        if (r.start > 0 && r.kind != 'event') r,
    ];
    // A connection that stays open says nothing about what else is slow.
    final brief = [
      for (final r in shown)
        if (r.kind == 'http') r,
    ];
    final spans = [
      for (final r in brief.isEmpty ? shown : brief) ...[
        (_from(r), _from(r) + max<int>(r.duration.inMicroseconds, 1)),
        // Browsers connect ahead, so there may be a pause between.
        if (r.setup case final s? when s.before)
          (_from(r) + s.at.inMicroseconds, _from(r) + s.at.inMicroseconds + max<int>(s.total.inMicroseconds, 1)),
      ],
    ]..sort((a, b) => a.$1.compareTo(b.$1));
    if (spans.isEmpty) return Timeline._(records, const [], const []);

    // What belongs together, with the long pauses between.
    final busy = [spans.first];
    for (final (from, to) in spans.skip(1)) {
      final last = busy.last;
      if (from - last.$2 > _pause) {
        busy.add((from, to));
      } else {
        busy.last = (last.$1, max<int>(last.$2, to));
      }
    }
    final count = busy.length - 1, gap = count == 0 ? 0.0 : min(.04, .4 / count);
    final sum = busy.fold(0, (sum, b) => sum + b.$2 - b.$1), scale = (1 - gap * count) / sum;
    final pieces = <_Piece>[], pauses = <double>[];
    var x = 0.0;
    for (final (i, (from, to)) in busy.indexed) {
      if (i > 0) {
        pieces.add((from: busy[i - 1].$2, to: from, x: x, width: gap));
        pauses.add(x + gap / 2);
        x += gap;
      }
      final width = (to - from) * scale;
      pieces.add((from: from, to: to, x: x, width: width));
      x += width;
    }
    return Timeline._(records, pieces, pauses);
  }

  /// The longest pause that keeps its length, in microseconds.
  static const _pause = 1000000;

  static int _from(Summary r) => r.start * 1000;

  final List<Summary> _records;
  final List<_Piece> _pieces;

  /// Where pauses were shortened.
  final List<double> pauses;

  double _at(int time) {
    for (final p in _pieces) {
      if (time <= p.to) return p.x + p.width * max(0, time - p.from) / (p.to - p.from);
    }
    return 1;
  }

  /// Null for what is not on the axis.
  Bar? bar(Summary r) {
    if (_pieces.isEmpty || r.start <= 0 || r.kind == 'event') return null;
    final from = _from(r), all = r.duration.inMicroseconds, first = r.firstByte.inMicroseconds;
    return (
      start: _at(from),
      // Without an answer, all of it was waiting.
      answer: _at(from + (first > 0 ? min(first, all) : all)),
      // One that is still running reaches up to now.
      end: r.done ? _at(from + all) : 1,
      setup: [
        if (r.setup case final s?)
          for (final after in [Duration.zero, s.dns, s.dns + s.connect + s.tunnel, s.total])
            _at(from + (s.at + after).inMicroseconds),
      ],
    );
  }

  @override
  bool operator ==(Object other) => other is Timeline && listEquals(_records, other._records);

  @override
  int get hashCode => _records.length;
}

typedef _Piece = ({int from, int to, double x, double width});
