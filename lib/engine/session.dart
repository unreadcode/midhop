import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' hide Summary;

import 'client.dart';
import 'launcher.dart';
import 'models.dart';
import 'prefs.dart';

enum Phase { starting, ready, stopped }

enum StopReason { unknown, crashed, missing, silent, otherVersion }

/// The app's view of the engine: connection, list and selection. Only rows
/// near the visible part of the list are held here.
class EngineSession extends ChangeNotifier {
  EngineSession(this._launcher) : prefs = Prefs('${_launcher.directory}${Platform.pathSeparator}ui.json');

  /// What the user arranged, kept between runs.
  final Prefs prefs;

  static const protocol = 7;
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
  Filter? _shown; // what the pages were loaded with

  /// The content of some requests is still being searched.
  bool searching = false;

  /// The hosts and programs behind the requests that the filter lets through.
  Groups groups = const Groups();
  (int, Filter)? _groupsAt; // what they were counted at

  /// The messages that wait at breakpoints, oldest first.
  List<Held> held = const [];
  int _heldAt = 0;

  /// The request whose detail is open, and its row if the filter shows it.
  int? selected, selectedIndex;

  /// All chosen requests, [selected] among them.
  Set<int> picked = const {};

  /// Grows when the list should bring the selected row into view.
  int reveal = 0;

  /// Grows whenever the engine reports a change.
  int tick = 0;

  EngineClient? get client => _client;

  Summary? row(int index) {
    final page = _pages[index ~/ pageSize];
    final i = index % pageSize;
    return page != null && i < page.length ? page[i] : null;
  }

  /// The loaded rows by their IDs.
  Map<int, Summary> get loaded => {
    for (final page in _pages.values)
      for (final r in page) r.id: r,
  };

  /// Where a loaded row stands in the list.
  int? indexOf(int id) {
    for (final MapEntry(key: p, value: page) in _pages.entries) {
      final i = page.indexWhere((r) => r.id == id);
      if (i >= 0) return p * pageSize + i;
    }
    return null;
  }

  /// Counts choices, so that a slow one does not replace a newer one.
  int _choice = 0;

  /// All hosts and programs seen, whatever the filter field says.
  Groups names = const Groups();

  /// Where a program is, or "" if that is not known.
  String pathOf(String app) => names.apps.where((g) => g.name == app).firstOrNull?.path ?? '';

  void _learnNames(Groups g, bool all) {
    List<Group> join(List<Group> old, List<Group> now) {
      final have = {for (final n in now) n.name};
      return [...now, ...old.where((n) => !have.contains(n.name))];
    }

    names = all ? g : Groups(hosts: join(names.hosts, g.hosts), apps: join(names.apps, g.apps));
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
    filter = filter.copyWith(after: 0, marked: false); // IDs start over
    _unselect();
    phase = Phase.ready;
    _events = client.events().listen(
      (e) {
        final news = e.status != this.status;
        this.status = e.status;
        count = e.count;
        tick++;
        if (news) _notify(); // the rows tell on their own
        unawaited(refresh());
        unawaited(_loadHeld());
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
    _shown = null;
    searching = false;
    held = const [];
    _heldAt = 0;
    total = 0;
    groups = names = const Groups();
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
    // The rows on screen stay until the new ones are here.
    // What the new filter may hide must not stay chosen unseen.
    if (f.copyWith(sort: '') != filter.copyWith(sort: '')) {
      _choice++;
      picked = {?selected};
    }
    filter = f;
    _notify();
    unawaited(refresh());
  }

  void clear() {
    _unselect();
    setFilter(filter.copyWith(after: count, marked: false));
  }

  void _unselect() {
    _choice++;
    selected = selectedIndex = null;
    picked = const {};
  }

  void select(int? id, {int? index}) {
    _unselect();
    if (id != null) {
      selected = id;
      selectedIndex = index;
      picked = {id};
      if (index == null) {
        reveal++;
        unawaited(refresh()); // finds the row
      }
    }
    _notify();
  }

  /// Adds one request to the chosen ones, or takes it out.
  void toggle(int id, int index) {
    _choice++;
    picked = picked.contains(id) ? ({...picked}..remove(id)) : {...picked, id};
    if (picked.contains(id)) {
      selected = id;
      selectedIndex = index;
    } else if (selected == id) {
      selected = picked.isEmpty ? null : picked.last;
      selectedIndex = null;
      if (selected != null) unawaited(refresh()); // finds the row
    }
    _notify();
  }

  /// More than this at once would only be slow.
  static const mostPicked = 5000;

  /// Chooses the rows between two others, both included. The detail stays at
  /// the request it shows, if that is one of them.
  Future<void> pickRange(int from, int to) async {
    final client = this.client, wanted = filter;
    if (client == null) return;
    final choice = ++_choice;
    final first = max(0, min(from, to)), end = min(max(from, to) + 1, first + mostPicked);
    final ids = <int>{};
    try {
      while (first + ids.length < end) {
        final got = await client.records(wanted, offset: first + ids.length, limit: min(500, end - first - ids.length));
        final before = ids.length;
        ids.addAll(got.records.map((r) => r.id));
        if (ids.length == before) break;
      }
    } on EngineError catch (e) {
      debugPrint('range: $e');
      return;
    } on IOException {
      return; // the event stream reports a lost engine
    }
    if (ids.isEmpty || choice != _choice || wanted != filter || client != this.client) return;
    picked = ids;
    if (!ids.contains(selected)) {
      selected = to >= from ? ids.last : ids.first;
      selectedIndex = to >= from ? first + ids.length - 1 : first;
      unawaited(refresh()); // the list may have moved meanwhile
    }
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
    final client = _client, wanted = filter, asked = selected;
    if (client == null) return;
    final from = _first ~/ pageSize, to = max(from, _last ~/ pageSize);
    try {
      final got = await client.records(wanted, offset: from * pageSize, limit: (to - from + 1) * pageSize, find: asked);
      if (client != _client || wanted != filter) return;
      // Scrolling does not change the groups.
      final at = (tick, wanted);
      if (at != _groupsAt) {
        final counts = await client.groups(wanted);
        if (client != _client || wanted != filter) return;
        if (counts != groups) groups = counts;
        _learnNames(counts, wanted.query.trim().isEmpty && !wanted.marked && wanted.only.isEmpty);
        _groupsAt = at;
      }
      if (wanted != _shown) {
        _pages.clear();
        if (_shown != null && selected != null) reveal++;
        _shown = wanted;
      }
      total = got.total;
      searching = got.searching;
      if (asked != null && asked == selected) selectedIndex = got.index < 0 ? null : got.index;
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

  Future<void> _loadHeld() async {
    final client = _client, version = status?.held ?? 0;
    if (client == null || version == _heldAt) return;
    _heldAt = version;
    try {
      final list = await client.held();
      if (client != _client || version != _heldAt) return;
      held = list;
      _notify();
    } on EngineError catch (e) {
      debugPrint('held: $e');
    } on IOException {
      // The event stream reports a lost engine.
    }
  }

  /// Lets a message at a breakpoint go on.
  Future<void> release(int id, {bool abort = false, Map<String, Object>? edit}) async {
    try {
      await connected.release(id, abort: abort, edit: edit);
    } on EngineError catch (e) {
      if (e.code != 404) rethrow; // it is gone already
    }
    held = [
      for (final h in held)
        if (h.id != id) h,
    ];
    _notify();
  }

  Future<void> releaseAll() async {
    try {
      for (final h in held) {
        await release(h.id);
      }
    } on EngineError catch (e) {
      debugPrint('release: $e');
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
