import 'dart:async';

import 'package:flutter/foundation.dart';

import 'check.dart';
import 'cookies.dart';
import 'http_file.dart';
import 'json_path.dart';
import 'models.dart';
import 'request_parts.dart';
import 'session.dart';
import 'take.dart';

/// The answer did not end in time.
class TookTooLong implements Exception {}

/// Its address turned out to be that of a WebSocket.
class IsSocket implements Exception {}

/// The engine is not there.
class NoEngine implements Exception {}

enum RunState { waiting, running, passed, failed }

/// A request of a group that is run.
class RunItem {
  RunItem(this.request) : on = canRun(request);

  /// A WebSocket has no answer to wait for.
  static bool canRun(Saved r) => !isSocketUrl(r.url) && r.method != 'WEBSOCKET';

  Saved request;
  bool on;
  RunState state = RunState.waiting;

  /// The record, once it was sent.
  int? id;
  Detail? detail;

  /// Why it failed, if the answer does not tell.
  Object? problem;

  /// What should have been in the answer.
  List<Take> missing = const [];

  /// The checks that do not hold, with what was there instead.
  List<Checked> broken = const [];

  void _clear() {
    state = RunState.waiting;
    id = detail = problem = null;
    missing = const [];
    broken = const [];
  }
}

/// Sends the requests of a file one after the other. Each can use what those
/// before it took from their answers.
class GroupRun extends ChangeNotifier {
  GroupRun(this._session, this.path, {this.patience = const Duration(minutes: 1)}) {
    reload();
    HttpSource.saved.addListener(reload);
  }

  final EngineSession _session;
  final String path;

  /// How long to wait for the end of an answer. A stream may have none.
  final Duration patience;

  late HttpSource _source;
  List<RunItem> items = const [];
  bool stopAtFailure = true, running = false;
  bool _stopped = false, _gone = false;

  /// Why the file cannot be read, or empty.
  String get error => _source.error;

  Iterable<RunItem> get chosen => items.where((i) => i.on);
  int get finished => chosen.where((i) => i.state.index >= RunState.passed.index).length;
  int get failures => chosen.where((i) => i.state == RunState.failed).length;

  /// Takes over what changed in the file, but not while it is run.
  void reload() {
    if (running) return;
    _source = HttpSource.read(path);
    final before = [...items];
    items = [
      for (final r in _source.file.requests)
        if (before.indexWhere((i) => i.request.same(r)) case final at when at >= 0)
          before.removeAt(at)..request = r
        else
          RunItem(r),
    ];
    if (!_gone) notifyListeners();
  }

  void choose(RunItem item, {required bool on}) {
    if (running) return;
    item.on = on;
    notifyListeners();
  }

  void setStopAtFailure(bool on) {
    stopAtFailure = on;
    notifyListeners();
  }

  /// Moves a request to another place in the file.
  Future<Change?> move(int from, int to) async => running ? null : await _source.reorder(from, to);

  /// What was sent already comes to its end all the same.
  void stop() {
    _stopped = true;
    if (!_gone) notifyListeners();
  }

  Future<void> start() async {
    if (running) return;
    reload();
    running = true;
    _stopped = false;
    for (final i in items) {
      i._clear();
    }
    notifyListeners();
    final environment = _session.prefs.environment.value;
    try {
      for (final item in [...chosen]) {
        if (_stopped) break;
        item.state = RunState.running;
        notifyListeners();
        try {
          await _send(item, environment);
        } on Exception catch (e) {
          item.problem = e;
        }
        if (_gone) return;
        if (_stopped && item.problem == null && !(item.detail?.done ?? false)) {
          item.state = RunState.waiting; // nobody waited for the rest
          break;
        }
        item.state = _passed(item) ? RunState.passed : RunState.failed;
        notifyListeners();
        if (item.problem is NoEngine || stopAtFailure && item.state == RunState.failed) break;
      }
    } finally {
      running = false;
      if (!_gone) reload();
    }
  }

  static bool _passed(RunItem i) {
    final d = i.detail;
    return i.problem == null &&
        i.missing.isEmpty &&
        d != null &&
        d.error.isEmpty &&
        d.status > 0 &&
        i.broken.isEmpty &&
        // An error may be what is asked for, but only a check of it says so.
        (d.status < 400 ? (d.grpc?.$1 ?? 0) == 0 : i.request.checks.any((c) => c.of == CheckOf.status)) &&
        (d.fault == null || i.request.checks.any(_ofErrors));
  }

  /// Whether a check is about the errors of GraphQL or JSON-RPC.
  static bool _ofErrors(Check c) =>
      c.of == CheckOf.json &&
      const {'errors', 'error'}.contains(JsonPath.parse(c.at)?.steps?.whereType<String>().firstOrNull);

  Future<void> _send(RunItem item, String environment) async {
    final client = _session.client, r = item.request;
    if (client == null) throw NoEngine();
    final ready = await _source.ready(r, environment);
    // Only now is it known where some go.
    if (isSocketUrl(ready.url)) throw IsSocket();
    final cookies = Cookies.of(_session);
    final id = await client.replay(
      method: ready.method,
      url: ready.url,
      headers: cookies.add(ready.headers, ready.url, environment),
      body: ready.body,
      pieces: ready.pieces,
      http1: ready.http1,
    );
    item.id = id;
    _session.sentFrom[id] = (_source, r);
    if (!_gone) notifyListeners();
    final waited = Stopwatch()..start();
    var taken = false;
    try {
      for (var pause = 20; ; pause = pause < 300 ? pause * 2 : 300) {
        item.detail = await client.record(id);
        taken = taken || cookies.take(item.detail!, ready.url, environment);
        if (item.detail!.done || _stopped) break;
        if (waited.elapsed > patience) throw TookTooLong();
        await Future<void>.delayed(Duration(milliseconds: pause));
      }
    } finally {
      // The answer may still come when nobody waits for it any more.
      if (!taken) unawaited(cookies.follow(_session, client, id, ready.url, environment));
    }
    if (item.detail!.done && r.checks.isNotEmpty) {
      item.broken = [
        for (final c in await checkAnswer(client, item.detail!, r.checks))
          if (!c.held) c,
      ];
    }
    if (item.detail!.done && r.takes.isNotEmpty) {
      item.missing = await takeAll(client, id, r.takes, source: path, environment: environment);
    }
  }

  @override
  void dispose() {
    _gone = _stopped = true;
    HttpSource.saved.removeListener(reload);
    super.dispose();
  }
}
