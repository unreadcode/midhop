import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/foundation.dart' hide Summary;

import 'client.dart';
import 'condition.dart';
import 'http_file.dart';
import 'launcher.dart';
import 'models.dart';
import 'prefs.dart';
import 'protos.dart';
import 'updates.dart';

enum Phase { starting, ready, stopped }

enum StopReason { unknown, crashed, missing, silent, otherVersion }

/// The app's view of the engine: connection, list and selection. Only rows
/// near the visible part of the list are held here.
class EngineSession extends ChangeNotifier {
  EngineSession(this._launcher) : prefs = Prefs('${_launcher.directory}${Platform.pathSeparator}ui.json') {
    if (protos.paths.isNotEmpty) unawaited(protos.use(protos.paths));
  }

  /// What the user arranged, kept between runs.
  final Prefs prefs;
  late final protos = Protos(prefs);
  late final updates = Updates(prefs, () => connected.newer());

  /// The file with the requests that the user keeps.
  String get favorites => '${_launcher.directory}${Platform.pathSeparator}favorites.http';

  static const protocol = 23;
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

  /// Whether the user wants all apps captured. An engine that has just become
  /// ready starts with it by itself.
  bool capturing = false;

  /// The user chose to capture although the certificate is not trusted.
  bool _untrusted = false;

  /// Why capturing did not start by itself, until the interface takes it.
  EngineError? _refusal;

  EngineError? takeRefusal() {
    final e = _refusal;
    _refusal = null;
    return e;
  }

  /// Turns capturing all apps on or off. Throws what the engine says.
  Future<void> capture(bool on, {bool untrusted = false}) async {
    capturing = on;
    if (untrusted) _untrusted = true;
    try {
      await client?.setSystemProxy(on, untrusted: on && _untrusted);
    } on EngineError {
      if (on) capturing = false; // the user decides again
      rethrow;
    }
  }

  /// The address of this computer that other devices may use, or "". Not kept
  /// between runs, because the next network may be a strange one.
  String _shared = '';

  Future<void> share(String ip) async {
    await connected.share(ip);
    _shared = ip;
  }

  /// An engine that was started again does not know what was shared.
  Future<void> _shareAgain() async {
    if (_shared.isEmpty || status?.managed != true || status!.shared.isNotEmpty) return;
    try {
      await share(_shared);
    } on EngineError catch (e) {
      debugPrint('share: $e');
      _shared = ''; // the network has changed
    } on IOException {
      // The event stream reports a lost engine.
    }
  }

  Future<void> _startCapture() async {
    // An engine in a terminal belongs to whoever started it.
    if (!capturing || status?.managed != true || status?.systemProxy != 'off') return;
    try {
      await capture(true);
    } on EngineError catch (e) {
      _refusal = e;
      _notify();
    } on IOException {
      // The event stream reports a lost engine.
    }
  }

  /// The root certificate, once it is known.
  Certificate? certificate;
  int count = 0;

  Filter filter = const Filter();

  /// The lines of the filter form, at least one. [filter] has those that count.
  List<Condition> conditions = [Condition()];

  /// Why the engine cannot use the filter, or empty.
  String filterError = '';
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

  /// The hosts and paths that are open in the tree, such as "a.test/v1". The
  /// oldest close by themselves, because each has to be counted. A change makes
  /// a new set.
  Set<String> opened = const {};
  static const _mostOpened = 100;

  /// Opens a host or a path, or closes it.
  void fold(String at) {
    final now = {...opened};
    if (!now.remove(at)) now.add(at);
    if (now.length > _mostOpened) now.remove(now.first);
    opened = now;
    _groupsAt = null;
    _notify();
    unawaited(refresh());
  }

  /// The messages that wait at breakpoints, oldest first.
  List<Held> held = const [];
  int _heldAt = 0;

  /// The request chosen last, and its row if the filter shows it.
  int? selected, selectedIndex;

  /// The detail is open. It shows [selected], whichever that is.
  bool _opened = false;

  /// The request whose detail is open.
  int? get detail => _opened ? selected : null;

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

  /// Texts for the user from work that goes on by itself.
  final _said = StreamController<String>.broadcast();
  Stream<String> get said => _said.stream;

  void say(String text) {
    if (!_disposed) _said.add(text);
  }

  /// The records of kept requests that were sent: the file as it was, and the
  /// request in it.
  final sentFrom = <int, (HttpSource, Saved)>{};

  /// The WebSockets that were opened again, with the records they are from.
  final reopened = <int, int>{};

  /// Uses a running engine, or starts one. The user should not have to know
  /// that there is an engine, so whatever can be put right is, without asking.
  Future<void> connect() {
    _losses = 0;
    return _connect();
  }

  Future<void> _connect() async {
    _drop();
    phase = Phase.starting;
    message = '';
    _notify();
    final client = EngineClient(_launcher.socketPath);
    _client = client;
    var status = await _probe(client);
    if (status != null && status.protocol != protocol && status.managed) {
      // Left over from another version of this app.
      await _end(client);
      status = null;
    }
    if (status == null) {
      final engine = _launcher.find();
      if (engine == null) return _stop(StopReason.missing);
      // The second try is for an engine that ended for a passing reason.
      for (var tries = 0; tries < 2 && status == null && !_disposed; tries++) {
        final int pid;
        try {
          pid = await _launcher.start(engine);
        } on ProcessException catch (e) {
          return _stop(StopReason.unknown, e.message);
        }
        // It may have to wait for the previous one to give the system proxy back.
        for (final waited = Stopwatch()..start(); waited.elapsed < _patience && status == null && !_disposed;) {
          await Future<void>.delayed(const Duration(milliseconds: 50));
          final runs = _launcher.runs(pid);
          status = await _probe(client);
          if (!runs) break;
        }
      }
      if (status == null) return _stop(StopReason.silent, await _launcher.lastMessage());
    }
    if (_disposed) return;
    if (status.protocol != protocol) return _stop(StopReason.otherVersion);
    this.status = status;
    filter = filter.copyWith(after: 0, marked: false); // IDs start over
    _unselect();
    phase = Phase.ready;
    _running
      ..reset()
      ..start();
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
    if (status.systemProxy == 'on') capturing = true;
    _notify();
    unawaited(loadCertificate());
    unawaited(_startCapture());
    unawaited(_shareAgain());
    updates.start();
  }

  /// Asks again whether the certificate is trusted, which can also change
  /// outside of the app.
  Future<void> loadCertificate() async {
    final client = this.client;
    if (client == null) return;
    try {
      final now = await client.certificate();
      if (client != this.client) return;
      certificate = now;
      _notify();
    } on EngineError catch (e) {
      debugPrint('certificate: $e');
    } on IOException {
      // The event stream reports a lost engine.
    }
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

  static const _patience = Duration(seconds: 35);

  /// Ends an engine of another version and waits until it is gone.
  Future<void> _end(EngineClient client) async {
    try {
      await client.shutdown(keep: true);
    } on EngineError catch (e) {
      debugPrint('shutdown: $e');
    } on IOException {
      // It is gone already.
    }
    for (var i = 0; i < 100 && await _probe(client) != null; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  }

  bool _quitting = false;

  /// How often the engine was lost lately, and since when it has been running.
  int _losses = 0;
  final _running = Stopwatch();

  /// Brings the engine back, unless it keeps failing.
  Future<void> _lostEngine(EngineClient client) async {
    if (client != _client || _disposed || _quitting) return;
    if (_running.elapsed > const Duration(minutes: 1)) _losses = 0;
    if (_losses++ >= 3) return _stop(StopReason.crashed);
    // Another program has the system proxy now, which is respected. Otherwise
    // the guardian gave it back, and capturing starts again.
    if (status?.systemProxy == 'lost') capturing = false;
    await _connect();
  }

  Future<void> _stop(StopReason why, [String text = '']) async {
    _drop();
    phase = Phase.stopped;
    reason = why;
    message = text;
    _notify();
  }

  void _drop() {
    _events?.cancel().ignore(); // closing the client below ends it with an error
    _events = null;
    _client?.close();
    _client = null;
    status = null;
    certificate = null;
    sentFrom.clear(); // IDs start over
    reopened.clear();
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

  /// Whether the filter form is open. Closing it keeps the conditions.
  bool filtering = false;

  void showFilter(bool open) {
    if (open == filtering) return;
    filtering = open;
    _notify();
  }

  void setConditions(List<Condition> lines) {
    conditions = lines.isEmpty ? [Condition()] : lines;
    final next = filter.copyWith(
      where: [
        for (final c in conditions)
          if (c.counts) c,
      ],
    );
    next == filter ? _notify() : setFilter(next);
  }

  /// Adds a line to the form, in place of one that is still blank.
  void addCondition(Condition c) => setConditions([
    for (final old in conditions)
      if (!old.isBlank && old != c) old,
    c,
  ]);

  /// Lets everything through that was not cleared.
  void resetFilter() {
    conditions = [Condition()];
    setFilter(Filter(after: filter.after, sort: filter.sort));
  }

  void clear() {
    _unselect();
    setFilter(filter.copyWith(after: count, marked: false));
  }

  void _unselect() {
    _choice++;
    selected = selectedIndex = null;
    picked = const {};
    _opened = false;
  }

  /// Chooses one request, or none. Its detail opens if [open] says so, and an
  /// open one goes on to it.
  void select(int? id, {int? index, bool open = false}) {
    final opened = _opened || open;
    _unselect();
    if (id != null) {
      _opened = opened;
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

  /// Closes the detail. The request stays chosen.
  void closeDetail() {
    _opened = false;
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
      if (selected == null) _opened = false;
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
        final counts = await client.groups(wanted, open: opened);
        if (client != _client || wanted != filter) return;
        if (counts != groups) groups = counts;
        _learnNames(counts, wanted.where.isEmpty && !wanted.marked && wanted.only.isEmpty);
        _groupsAt = at;
      }
      if (wanted != _shown) {
        _pages.clear();
        if (_shown != null && selected != null) reveal++;
        _shown = wanted;
      }
      total = got.total;
      filterError = '';
      searching = got.searching;
      if (asked != null && asked == selected) selectedIndex = got.index < 0 ? null : got.index;
      for (var p = from; p <= to; p++) {
        final start = min((p - from) * pageSize, got.records.length);
        _pages[p] = got.records.sublist(start, min(start + pageSize, got.records.length));
      }
      if (_pages.length > _maxPages) _pages.removeWhere((p, _) => p < from - 2 || p > to + 2);
      _notify();
    } on EngineError catch (e) {
      if (client != _client || wanted != filter) return;
      debugPrint('records: $e');
      if (e.code == HttpStatus.badRequest && e.message != filterError) {
        filterError = e.message; // the rows stay as they are
        _notify();
      }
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
    _quitting = true;
    if (status?.managed ?? false) {
      try {
        await _client?.shutdown(after: filter.after).timeout(const Duration(seconds: 3));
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
    unawaited(_said.close());
    updates.dispose();
    _drop();
    super.dispose();
  }
}
