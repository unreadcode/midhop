import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'client.dart';
import 'environments.dart';
import 'format.dart';
import 'http_file.dart';
import 'library.dart';
import 'models.dart';
import 'request_parts.dart';
import 'session.dart';

/// Why a captured request cannot be kept.
enum Unfit { noRequest, notText, notAll, format, gone }

/// One of the captured requests to keep.
class KeepItem {
  KeepItem._(this.id, this.start, this.method, this.url, {this.request, this.unfit, this.problem = ''});

  final int id;
  final DateTime start;
  final String method, url;

  /// As it goes into the file, or null if it is [unfit].
  final Saved? request;
  final Unfit? unfit;

  /// What the engine said, if it is gone.
  final String problem;

  /// Whether an earlier one is the same.
  bool repeated = false;
  bool? _choice;

  bool get on => request != null && (_choice ?? !repeated);
}

/// Where the value of the variable for the server is, or has to go.
enum _Base { there, shared, file }

/// Several captured requests on their way into one .http file, the oldest
/// first.
class KeepMany extends ChangeNotifier {
  /// [asSaved] makes a request to keep, with its name, or null if the body is
  /// not text or not all there.
  KeepMany(this._session, Iterable<int> ids, this._library, this._asSaved)
    : count = ids.length,
      _ids = (ids.toList()..sort()).take(most).toList() {
    unawaited(_load());
  }

  /// More bodies than these are not held at once.
  static const most = 200;
  static const variable = 'baseUrl';

  final EngineSession _session;
  final Library _library;
  final Saved? Function(Detail d, BodyData? body) _asSaved;
  final List<int> _ids;

  /// How many were chosen in the list.
  final int count;
  int get total => _ids.length;
  final items = <KeepItem>[];

  /// Whether the engine went away before all were here.
  bool lost = false;
  bool _closed = false;
  int _next = 0;

  bool get loading => !lost && items.length < total;
  List<KeepItem> get chosen => [
    for (final i in items)
      if (i.on) i,
  ];

  void choose(KeepItem i, {required bool on}) {
    i._choice = on;
    notifyListeners();
  }

  @override
  void dispose() {
    _closed = true;
    super.dispose();
  }

  Future<void> _load() async {
    final client = _session.client;
    if (client == null) {
      lost = true;
      return;
    }
    Future<void> work() async {
      while (!_closed && !lost && _next < _ids.length) {
        final id = _ids[_next++];
        try {
          final item = await _item(client, id);
          if (!_closed) _add(item);
        } on IOException {
          lost = true;
          if (!_closed) notifyListeners();
        }
      }
    }

    await Future.wait([for (var i = 0; i < 4; i++) work()]);
  }

  Future<KeepItem> _item(EngineClient client, int id) async {
    Detail? d;
    try {
      d = await client.record(id);
      final got = d;
      KeepItem item({Saved? request, Unfit? unfit}) =>
          KeepItem._(id, got.start ?? _never, got.method, got.url, request: request, unfit: unfit);
      if (d.kind != 'http' && d.kind != 'websocket') return item(unfit: Unfit.noRequest);
      BodyData? body;
      if (!isSocket(d) && d.request.size > 0) {
        if (d.request.truncated.isNotEmpty) return item(unfit: Unfit.notAll);
        body = await client.body(id, response: false, limit: editLimit);
        if (body.problem.isNotEmpty || body.bytes.length >= editLimit) return item(unfit: Unfit.notAll);
      }
      final request = _asSaved(d, body);
      if (request == null) return item(unfit: Unfit.notText);
      try {
        HttpFile.parse('').add(request);
      } on NotStorable {
        return item(unfit: Unfit.format);
      }
      return item(request: request);
    } on EngineError catch (e) {
      final row = _session.loaded[id];
      return KeepItem._(
        id,
        d?.start ?? (row == null ? _never : DateTime.fromMillisecondsSinceEpoch(row.start)),
        d?.method ?? row?.method ?? '',
        d?.url ?? row?.url ?? '',
        unfit: Unfit.gone,
        problem: e.message,
      );
    }
  }

  static final _never = DateTime.fromMillisecondsSinceEpoch(0);

  void _add(KeepItem item) {
    items
      ..add(item)
      ..sort(
        (a, b) => switch (a.start.compareTo(b.start)) {
          0 => a.id.compareTo(b.id),
          final c => c,
        },
      );
    final seen = <String>{};
    for (final i in items) {
      if (i.request case final r?) i.repeated = !seen.add(_key(r));
    }
    notifyListeners();
  }

  /// Fields that differ each time the same request is made.
  static final _volatile = RegExp(
    r'^(date|age|cache-control|pragma|priority|if-none-match|if-modified-since|if-range|content-length|'
    r'(x-)?(request|correlation)-id|idempotency-key|traceparent|tracestate|baggage|sentry-trace|x-amzn-trace-id|'
    r'x-b3-.*|x-datadog-.*|sec-fetch-.*)$',
  );

  final _keys = Expando<String>();

  String _key(Saved r) => _keys[r] ??= [
    r.method,
    r.url,
    ...[
      for (final h in headerPairs(r.headers))
        if (!_volatile.hasMatch(h.name.toLowerCase())) '${h.name.toLowerCase()}: ${h.value}',
    ]..sort(),
    '',
    r.body,
  ].join('\n');

  /// The server that all chosen ones share, or null. That of a WebSocket would
  /// be of no use for requests.
  String? get _server {
    String? server;
    for (final i in chosen) {
      final own = RegExp(r'^https?://[^/?#\s]+', caseSensitive: false).stringMatch(i.request!.url);
      if (own == null || server != null && own != server) return null;
      server = own;
    }
    return server;
  }

  (String?, String)? _asked;
  bool _can = false;

  /// The server that a variable can stand for in the file [path], or in a new
  /// group if that is null. Null if there is none, or if the variable has
  /// another value there.
  String? serverFor(String? path) {
    final server = _server;
    if (server == null) return null;
    if (_asked != (path, server)) {
      _asked = (path, server);
      _can = _baseIn(path, server) != null;
    }
    return _can ? server : null;
  }

  _Base? _baseIn(String? path, String server) {
    final all = Environments.near(path ?? _library.own);
    if (all.bad.isNotEmpty) return null;
    // The value of an environment wins over all others. If some have one, one of
    // them has to be for this server.
    final chosen = {for (final name in all.names) ?all.values(name)[variable]};
    if (chosen.isNotEmpty && !chosen.contains(server)) return null;
    final shared = all.values(Environments.shared)[variable];
    final now = path == null ? shared : HttpSource.read(path, mayMiss: true).file.variables[variable] ?? shared;
    if (now == server) return _Base.there;
    if (path == null) return now == null ? _Base.shared : _Base.file;
    // Next to the files of others, no new ones appear.
    return now == null && _library.isOwn(path) ? _Base.shared : null;
  }

  /// Keeps the chosen ones in the file [path], or in a new group with the
  /// [name], all or none. With [useServer], a variable stands for their server.
  Future<void> save({String? path, String name = '', bool useServer = false}) async {
    var list = [for (final i in chosen) i.request!];
    var before = '';
    void Function()? then;
    if (useServer) {
      final server = _server, base = server == null ? null : _baseIn(path, server);
      if (server == null || base == null) throw ChangedMeanwhile();
      list = [for (final r in list) r.at('{{$variable}}${r.url.substring(server.length)}')];
      if (base == _Base.file) before = '@$variable = $server\n';
      if (base == _Base.shared) {
        then = () => Environments.near(path ?? _library.own).put('', {variable: server});
      }
    }
    if (path == null) {
      await _library.addGroup(name, HttpFile.parse(before).addAll(list), then);
    } else {
      await HttpSource.read(path, mayMiss: true).addAll(list, then);
    }
  }
}
