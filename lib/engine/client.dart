import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';
import 'stats.dart';
import 'upload.dart';

/// The engine refused a request.
class EngineError implements Exception {
  EngineError(this.code, this.message);
  final int code;
  final String message;

  /// Capturing everything needs a trusted certificate.
  bool get needsTrust => code == HttpStatus.preconditionFailed;

  @override
  String toString() => message;
}

class EngineEvent {
  EngineEvent(this.count, this.status);
  final int count;
  final EngineStatus status;
}

class BodyData {
  BodyData(this.bytes, this.encoding, {this.problem = ''});
  final Uint8List bytes;

  /// The content encoding that is still applied, or empty.
  final String encoding;

  /// Why there are no bytes, although there were some.
  final String problem;
}

/// Talks HTTP to the engine through its local socket.
class EngineClient {
  EngineClient(this._socketPath);

  final String _socketPath;
  late final HttpClient _http = HttpClient()
    ..connectionFactory = ((_, _, _) =>
        Socket.startConnect(InternetAddress(_socketPath, type: InternetAddressType.unix), 0))
    ..findProxy = ((_) => 'DIRECT');

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri(scheme: 'http', host: 'engine', path: path, queryParameters: query);

  Future<HttpClientResponse> _send(String method, Uri uri, [Object? body, Future<void>? givenUp]) async {
    final HttpClientRequest request;
    try {
      request = await _http.openUrl(method, uri);
    } on StateError {
      throw const SocketException('the engine is gone'); // closed by the session
    }
    if (givenUp != null) unawaited(givenUp.then((_) => request.abort()));
    if (body is Stream<List<int>>) {
      await request.addStream(body);
    } else if (body != null) {
      final bytes = utf8.encode(jsonEncode(body));
      request
        ..contentLength = bytes.length
        ..add(bytes);
    }
    final response = await request.close();
    if (response.statusCode < 400) return response;
    final text = await utf8.decodeStream(response);
    String message;
    try {
      message = (jsonDecode(text) as Map<String, dynamic>)['error'] as String;
    } on Object {
      message = text;
    }
    throw EngineError(response.statusCode, message);
  }

  Future<Map<String, dynamic>> _json(String method, Uri uri, [Object? body, Future<void>? givenUp]) async =>
      jsonDecode(await utf8.decodeStream(await _send(method, uri, body, givenUp))) as Map<String, dynamic>;

  Future<EngineStatus> status() async => EngineStatus.fromJson(await _json('GET', _uri('/status')));

  /// Asks GitHub for a newer release. Null if there is none.
  Future<Release?> newer() async {
    final j = await _json('GET', _uri('/update')), version = j['version'] as String;
    return version.isEmpty ? null : Release(version, j['url'] as String);
  }

  Map<String, String> _query(Filter filter) => {
    if (filter.where.isNotEmpty) 'where': jsonEncode(filter.where),
    if (filter.only.isNotEmpty) 'only': filter.only,
    if (filter.host.isNotEmpty) 'host': filter.host,
    if (filter.path.isNotEmpty) 'path': filter.path,
    if (filter.app.isNotEmpty) 'app': filter.app,
    if (filter.marked) 'marked': '1',
    if (filter.sort.isNotEmpty) 'sort': filter.sort,
    'after': '${filter.after}',
  };

  /// Up to 500 rows of the list. [find] asks where a record stands in it.
  Future<Page> records(Filter filter, {required int offset, required int limit, int? find}) async {
    final j = await _json(
      'GET',
      _uri('/records', {..._query(filter), 'offset': '$offset', 'limit': '$limit', if (find != null) 'find': '$find'}),
    );
    return Page(
      j['total'] as int,
      [for (final r in j['records'] as List) Summary.fromJson(r as Map<String, dynamic>)],
      searching: j['searching'] as bool,
      index: j['index'] as int,
    );
  }

  Future<void> mark(Iterable<int> ids, bool on) => _json('PUT', _uri('/marks'), {'ids': ids.toList(), 'on': on});

  /// Lets requests pass without recording them, or ends that.
  Future<void> setRecording(bool on) => _json('PUT', _uri('/recording'), {'on': on});

  /// The matching requests by host and by program. Each list disregards the
  /// filter's own choice in it, and the total disregards both.
  ///
  /// [open] names the hosts and paths of which the next level is wanted, too.
  Future<Groups> groups(Filter filter, {Iterable<String> open = const []}) async {
    final j = await _json(
      'GET',
      _uri('/groups', {..._query(filter), if (open.isNotEmpty) 'open': jsonEncode(open.toList())}),
    );
    List<Group> read(Object? list, String name) => [
      for (final g in (list as List? ?? const []).cast<Map<String, dynamic>>())
        Group(
          g[name] as String,
          g['count'] as int,
          path: g['path'] as String? ?? '',
          hosts: read(g['hosts'], 'host'),
          alone: g['alone'] as bool? ?? false,
          more: g['more'] as bool? ?? false,
        ),
    ];
    return Groups(
      total: j['total'] as int,
      marked: j['marked'] as int,
      bytes: j['bytes'] as int? ?? 0,
      hosts: read(j['hosts'], 'host'),
      apps: read(j['apps'], 'app'),
      levels: {
        for (final MapEntry(:key, :value) in (j['levels'] as Map<String, dynamic>? ?? const {}).entries)
          key: Level(read((value as Map)['paths'], 'name'), value['rest'] as int? ?? 0),
      },
    );
  }

  /// The figures of the matching requests, in all and by group.
  Future<Stats> stats(Filter filter, StatsBy by) async =>
      Stats.fromJson(by, await _json('GET', _uri('/stats', {..._query(filter), 'by': by.name})));

  Future<Detail> record(int id) async => Detail.fromJson(await _json('GET', _uri('/records/$id')));

  /// The events of a stream or the messages of a WebSocket, and how many there
  /// are in all.
  Future<(int, List<Message>)> messages(int id, {required int offset, required int limit}) async {
    final j = await _json('GET', _uri('/records/$id/messages', {'offset': '$offset', 'limit': '$limit'}));
    return (j['total'] as int, [for (final m in j['messages'] as List) Message.fromJson(m as Map<String, dynamic>)]);
  }

  /// Sends a request again and returns the new record. A WebSocket whose server
  /// is still to be reached can be [givenUp].
  Future<int> replay({
    required String method,
    required String url,
    required String headers,
    String body = '',
    List<Piece> pieces = const [],
    int bodyFrom = 0,
    bool http1 = false,
    Future<void>? givenUp,
  }) async =>
      (await _json('POST', _uri('/replay'), {
            'method': method,
            'url': url,
            'header': headers,
            'body': body,
            'body_from': bodyFrom,
            if (pieces.isNotEmpty)
              'parts': [
                for (final p in pieces) {'text': p.text, 'file': p.file},
              ],
            'http1': http1,
          }, givenUp))['id']
          as int;

  /// Sends a text over a WebSocket that was opened from here.
  Future<void> sendMessage(int id, String text) => _json('POST', _uri('/records/$id/messages'), {'text': text});

  Future<void> closeSocket(int id) => _json('POST', _uri('/records/$id/close'));

  /// The messages that wait at breakpoints, oldest first.
  Future<List<Held>> held() async => [
    for (final h in (await _json('GET', _uri('/held')))['held'] as List) Held.fromJson(h as Map<String, dynamic>),
  ];

  Future<Uint8List> heldBody(int id) async {
    final out = BytesBuilder(copy: false);
    await (await _send('GET', _uri('/held/$id/body'))).forEach(out.add);
    return out.takeBytes();
  }

  /// Lets a message go on: as it is, with changes, or not at all.
  Future<void> release(int id, {bool abort = false, Map<String, Object>? edit}) =>
      _json('PUT', _uri('/held/$id'), {'abort': abort, 'edit': edit != null, ...?edit});

  Future<List<Rule>> rules() async => _rules(await _json('GET', _uri('/rules')));

  Future<List<Rule>> saveRules(List<Rule> rules) async => _rules(await _json('PUT', _uri('/rules'), {'rules': rules}));

  List<Rule> _rules(Map<String, dynamic> j) => [
    for (final r in j['rules'] as List) Rule.fromJson(r as Map<String, dynamic>),
  ];

  Future<Settings> settings() async => Settings.fromJson(await _json('GET', _uri('/settings')));

  Future<Settings> saveSettings(Settings s) async => Settings.fromJson(await _json('PUT', _uri('/settings'), s));

  Future<void> goDirect() => _json('POST', _uri('/upstream/direct'));

  Future<Certificate> certificate() async => Certificate.fromJson(await _json('GET', _uri('/certificate')));

  Future<void> untrustCertificate() => _json('DELETE', _uri('/certificate/trust'));

  /// Writes the matching requests to a file, or only the ones named.
  Future<void> export(Filter filter, File to, {Iterable<int>? ids}) async {
    final r = await _send('GET', _uri('/har', ids == null ? _query(filter) : {'ids': ids.join(',')}));
    await r.pipe(to.openWrite());
  }

  /// Adds the requests in a HAR file to the list. Returns how many there were,
  /// the first of them, and what was wrong with the file after them, if
  /// anything.
  Future<(int, int, String)> import(File from) async {
    await from.length(); // a missing file is found before anything is sent
    final j = await _json('POST', _uri('/har', {'name': from.uri.pathSegments.last}), from.openRead());
    return (j['count'] as int, j['first'] as int, j['error'] as String? ?? '');
  }

  Future<BodyData> body(int id, {required bool response, required int limit}) async {
    final r = await _send(
      'GET',
      _uri('/records/$id/${response ? 'response' : 'request'}', {'decode': '1', 'limit': '$limit'}),
    );
    final out = BytesBuilder(copy: false);
    await r.forEach(out.add);
    return BodyData(out.takeBytes(), r.headers.value('x-encoding') ?? '');
  }

  Future<void> setSystemProxy(bool on, {bool untrusted = false}) =>
      _json('PUT', _uri('/system-proxy'), {'on': on, 'untrusted': untrusted});

  /// Lets other devices use the proxy at an address of this computer, or, with
  /// "", no longer.
  Future<void> share(String ip) => _json('PUT', _uri('/shared'), {'ip': ip});

  /// The devices that came in at that address, the latest first.
  Future<List<Device>> devices() async => [
    for (final d in (await _json('GET', _uri('/devices')))['devices'] as List)
      Device.fromJson(d as Map<String, dynamic>),
  ];

  Future<bool> trustCertificate() async => (await _json('POST', _uri('/certificate/trust')))['trusted'] as bool;

  /// Ends the engine. With [keep], the next one goes on with its requests.
  /// Otherwise that depends on the settings, and those up to [after] are gone
  /// in any case, unless they are marked.
  Future<void> shutdown({bool keep = false, int after = 0}) async =>
      (await _send('POST', _uri('/shutdown', {if (keep) 'keep': '1', if (after > 0) 'after': '$after'}))).drain<void>();

  /// Ends when the engine does.
  Stream<EngineEvent> events() async* {
    final response = await _send('GET', _uri('/events'));
    await for (final line in response.transform(utf8.decoder).transform(const LineSplitter())) {
      if (!line.startsWith('data: ')) continue;
      final j = jsonDecode(line.substring(6)) as Map<String, dynamic>;
      yield EngineEvent(j['count'] as int, EngineStatus.fromJson(j['status'] as Map<String, dynamic>));
    }
  }

  void close() => _http.close(force: true);
}
