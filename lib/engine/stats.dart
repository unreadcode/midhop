import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'client.dart';
import 'models.dart';
import 'session.dart';

/// What requests can be grouped by. The names go to the engine, see
/// engine/internal/capture/stats.go.
enum StatsBy { host, path, app, type }

/// The figures of some requests.
class Stat {
  const Stat({
    this.name = '',
    this.path = '',
    this.count = 0,
    this.failed = 0,
    this.received = 0,
    this.sent = 0,
    this.timed = 0,
    this.median = Duration.zero,
    this.p95 = Duration.zero,
    this.time = Duration.zero,
  });

  Stat.fromJson(Map<String, dynamic> j)
    : name = j['name'] as String,
      path = j['path'] as String? ?? '',
      count = j['count'] as int,
      failed = j['failed'] as int,
      received = j['received'] as int,
      sent = j['sent'] as int,
      timed = j['timed'] as int,
      median = Duration(microseconds: j['median_us'] as int),
      p95 = Duration(microseconds: j['p95_us'] as int),
      time = Duration(microseconds: j['time_us'] as int);

  /// The host, program or content type, or "" if there is none.
  final String name;

  /// Below the host, when grouped by path.
  final String path;
  final int count, failed;

  /// The sizes of the bodies.
  final int received, sent;

  /// How many the durations are about. Without any, they mean nothing.
  final int timed;
  final Duration median, p95, time;
}

class Stats {
  const Stats(this.by, this.total, this.rows, {this.rest = 0, this.searching = false});

  Stats.fromJson(this.by, Map<String, dynamic> j)
    : total = Stat.fromJson(j['total'] as Map<String, dynamic>),
      rows = [for (final r in j['rows'] as List) Stat.fromJson(r as Map<String, dynamic>)],
      rest = j['rest'] as int? ?? 0,
      searching = j['searching'] as bool;

  final StatsBy by;
  final Stat total;

  /// The largest groups first.
  final List<Stat> rows;

  /// How many smaller groups were left out.
  final int rest;

  /// The content of some requests is still being searched.
  final bool searching;
}

/// Keeps the figures for what the filter of the session lets through. While
/// requests arrive, it asks again after a pause, so that this costs little.
class StatsFeed extends ChangeNotifier {
  StatsFeed(this.session) {
    session.addListener(_changed);
    _changed();
  }

  static const pause = Duration(seconds: 1);

  final EngineSession session;

  /// The last figures, or null if there are none yet.
  Stats? stats;

  /// Why the engine did not give new ones, or empty.
  String error = '';

  StatsBy get by => _by;
  StatsBy _by = StatsBy.host;

  void group(StatsBy by) {
    if (by == _by) return;
    _by = by;
    notifyListeners();
    _ask(now: true);
  }

  EngineClient? _client;
  Filter? _filter;
  int _tick = -1;

  Timer? _timer;
  bool _busy = false, _again = false, _hurry = false, _disposed = false;
  final _rested = Stopwatch();

  void _changed() {
    // The order of the list makes no difference.
    final client = session.client, filter = session.filter.copyWith(sort: ''), tick = session.tick;
    final other = client != _client || filter != _filter;
    if (!other && tick == _tick) return;
    if (client != _client) {
      stats = null; // another engine has other requests
      error = '';
      notifyListeners();
    }
    _client = client;
    _filter = filter;
    _tick = tick;
    _ask(now: other);
  }

  /// Asks for the figures: at once, or when the pause is over.
  void _ask({required bool now}) {
    if (_busy) {
      _again = true;
      _hurry |= now;
      return;
    }
    final wait = !now && _rested.isRunning ? pause - _rested.elapsed : Duration.zero;
    if (wait > Duration.zero) {
      _timer ??= Timer(wait, () => unawaited(_load()));
    } else {
      unawaited(_load());
    }
  }

  Future<void> _load() async {
    _timer?.cancel();
    _timer = null;
    final client = _client, filter = _filter!, by = _by;
    if (client == null) return;
    bool current() => !_disposed && client == _client && filter == _filter && by == _by;
    _busy = true;
    try {
      final got = await client.stats(filter, by);
      if (current()) {
        stats = got;
        error = '';
        notifyListeners();
      }
    } on EngineError catch (e) {
      if (current()) {
        error = e.message; // the figures stay as they are
        notifyListeners();
      }
    } on IOException {
      // The session reports a lost engine.
    } finally {
      _busy = false;
      _rested
        ..reset()
        ..start();
    }
    if (_disposed || !_again) return;
    final hurry = _hurry;
    _again = _hurry = false;
    _ask(now: hurry);
  }

  @override
  void dispose() {
    _disposed = true;
    session.removeListener(_changed);
    _timer?.cancel();
    super.dispose();
  }
}
