import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' hide Summary;

import 'client.dart';
import 'launcher.dart';
import 'models.dart';

enum Phase { starting, ready, stopped }

enum StopReason { unknown, crashed, missing, silent, otherVersion }

/// The app's view of the engine: connection, list and selection. Only rows
/// near the visible part of the list are held here.
class EngineSession extends ChangeNotifier {
  EngineSession(this._launcher);

  static const protocol = 5;
  static const pageSize = 100;
  static const _maxPages = 40;

  final EngineLauncher _launcher;
  EngineClient? _client;

  /// The client, for work that cannot be left out silently.
  EngineClient get connected => client ?? (throw const SocketException('no engine'));
  StreamSubscription<EngineEvent>? _events;
  bool _disposed = false;

  Phase phase = Phase.starting;
  StopReason reason = StopReason.unknown;
  String message = '';
  EngineStatus? status;
  int count = 0;

  Filter filter = const Filter();
  int total = 0;
  final _pages = <int, List<Summary>>{};
  int _first = 0, _last = 0;
  bool _loading = false, _again = false;

  /// The hosts and programs behind the requests that the filter lets through.
  Groups groups = const Groups();
  (int, Filter)? _groupsAt; // what they were counted at

  int? selected;

  /// Grows whenever the engine reports a change.
  int tick = 0;

  EngineClient? get client => _client;

  Summary? row(int index) {
    final page = _pages[index ~/ pageSize];
    final i = index % pageSize;
    return page != null && i < page.length ? page[i] : null;
  }

  /// Uses a running engine, or starts one.
  Future<void> connect() async {
    _drop();
    phase = Phase.starting;
    message = '';
    _notify();
    final client = EngineClient(_launcher.socketPath);
    _client = client;
    var status = await _probe(client);
    if (status == null) {
      final engine = _launcher.find();
      if (engine == null) return _stop(StopReason.missing);
      try {
        await _launcher.start(engine);
      } on ProcessException catch (e) {
        return _stop(StopReason.unknown, e.message);
      }
      for (var i = 0; i < 80 && status == null && !_disposed; i++) {
        await Future<void>.delayed(const Duration(milliseconds: 100));
        status = await _probe(client);
      }
      if (status == null) return _stop(StopReason.silent, await _launcher.lastMessage());
    }
    if (_disposed) return;
    if (status.protocol != protocol) return _stop(StopReason.otherVersion);
    this.status = status;
    filter = Filter(query: filter.query, only: filter.only, host: filter.host, app: filter.app); // IDs start over
    selected = null;
    phase = Phase.ready;
    _events = client.events().listen(
      (e) {
        this.status = e.status;
        count = e.count;
        tick++;
        _notify();
        unawaited(refresh());
      },
      onError: (Object _) => _lostEngine(client),
      onDone: () => _lostEngine(client),
      cancelOnError: true,
    );
    _notify();
  }

  Future<EngineStatus?> _probe(EngineClient client) async {
    try {
      return await client.status();
    } on SocketException {
      return null;
    } on HttpException {
      return null;
    }
  }

  Future<void> _lostEngine(EngineClient client) async {
    if (client != _client || _disposed) return;
    await _stop(StopReason.crashed);
  }

  Future<void> _stop(StopReason why, [String text = '']) async {
    _drop();
    phase = Phase.stopped;
    reason = why;
    message = text;
    _notify();
  }

  void _drop() {
    unawaited(_events?.cancel());
    _events = null;
    _client?.close();
    _client = null;
    status = null;
    _pages.clear();
    total = 0;
    groups = const Groups();
    _groupsAt = null;
  }

  /// Tells which rows are on screen.
  void show(int first, int last) {
    if (first == _first && last == _last) return;
    _first = first;
    _last = last;
    unawaited(refresh());
  }

  void setFilter(Filter f) {
    filter = f;
    _pages.clear();
    _notify();
    unawaited(refresh());
  }

  void clear() {
    selected = null;
    setFilter(filter.copyWith(after: count));
  }

  void select(int? id) {
    selected = id;
    _notify();
  }

  /// Reloads the visible rows. Calls made meanwhile are merged into one.
  Future<void> refresh() async {
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    try {
      do {
        _again = false;
        await _load();
      } while (_again && !_disposed);
    } finally {
      _loading = false;
    }
  }

  Future<void> _load() async {
    final client = _client, wanted = filter;
    if (client == null) return;
    final from = _first ~/ pageSize, to = max(from, _last ~/ pageSize);
    try {
      final got = await client.records(wanted, offset: from * pageSize, limit: (to - from + 1) * pageSize);
      if (client != _client || wanted != filter) return;
      // Scrolling does not change the groups.
      final at = (tick, wanted);
      if (at != _groupsAt) {
        final counts = await client.groups(wanted);
        if (client != _client || wanted != filter) return;
        groups = counts;
        _groupsAt = at;
      }
      total = got.total;
      for (var p = from; p <= to; p++) {
        final start = min((p - from) * pageSize, got.records.length);
        _pages[p] = got.records.sublist(start, min(start + pageSize, got.records.length));
      }
      if (_pages.length > _maxPages) _pages.removeWhere((p, _) => p < from - 2 || p > to + 2);
      _notify();
    } on EngineError catch (e) {
      debugPrint('records: $e');
    } on IOException {
      // The event stream reports a lost engine.
    }
  }

  /// Leaves an engine alone that someone started in a terminal.
  Future<void> quit() async {
    if (status?.managed ?? false) {
      try {
        await _client?.shutdown().timeout(const Duration(seconds: 3));
      } on Object catch (e) {
        debugPrint('shutdown: $e');
      }
    }
  }

  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _drop();
    super.dispose();
  }
}
