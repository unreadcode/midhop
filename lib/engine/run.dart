import 'dart:async';

import 'package:flutter/foundation.dart';

import 'check.dart';
import 'http_file.dart';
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
  Future<void> move(int from, int to) async {
    if (!running) await _source.reorder(from, to);
  }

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
        // Who says what the answer has to be like may well expect a 404.
        (i.request.checks.isEmpty ? d.fault == null && d.status < 400 : i.broken.isEmpty);
  }

  Future<void> _send(RunItem item, String environment) async {
    final client = _session.client, r = item.request;
    if (client == null) throw NoEngine();
    final ready = await _source.ready(r, environment);
    // Only now is it known where some go.
    if (isSocketUrl(ready.url)) throw IsSocket();
    final id = await client.replay(
      method: ready.method,
      url: ready.url,
      headers: ready.headers,
      body: ready.body,
      pieces: ready.pieces,
      http1: ready.http1,
    );
    item.id = id;
    _session.sentFrom[id] = (path, r);
    if (!_gone) notifyListeners();
    final waited = Stopwatch()..start();
    for (var pause = 20; ; pause = pause < 300 ? pause * 2 : 300) {
      item.detail = await client.record(id);
      if (item.detail!.done || _stopped) break;
      if (waited.elapsed > patience) throw TookTooLong();
      await Future<void>.delayed(Duration(milliseconds: pause));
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
