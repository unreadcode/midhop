import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'models.dart';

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
  BodyData(this.bytes, this.encoding);
  final Uint8List bytes;

  /// The content encoding that is still applied, or empty.
  final String encoding;
}

/// Talks HTTP to the engine through its local socket.
class EngineClient {
  EngineClient(String socketPath) {
    final address = InternetAddress(socketPath, type: InternetAddressType.unix);
    _http = HttpClient()
      ..connectionFactory = ((_, _, _) => Socket.startConnect(address, 0))
      ..findProxy = ((_) => 'DIRECT');
  }

  late final HttpClient _http;

  Uri _uri(String path, [Map<String, String>? query]) =>
      Uri(scheme: 'http', host: 'engine', path: path, queryParameters: query);

  Future<HttpClientResponse> _send(String method, Uri uri, [Object? body]) async {
    final request = await _http.openUrl(method, uri);
    if (body != null) {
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

  Future<Map<String, dynamic>> _json(String method, Uri uri, [Object? body]) async =>
      jsonDecode(await utf8.decodeStream(await _send(method, uri, body))) as Map<String, dynamic>;

  Future<EngineStatus> status() async => EngineStatus.fromJson(await _json('GET', _uri('/status')));

  Map<String, String> _query(Filter filter) => {
    if (filter.query.trim().isNotEmpty) 'q': filter.query,
    if (filter.only.isNotEmpty) 'only': filter.only,
    if (filter.host.isNotEmpty) 'host': filter.host,
    if (filter.app.isNotEmpty) 'app': filter.app,
    'after': '${filter.after}',
  };

  Future<Page> records(Filter filter, {required int offset, required int limit}) async {
    final j = await _json('GET', _uri('/records', {..._query(filter), 'offset': '$offset', 'limit': '$limit'}));
    return Page(j['total'] as int, [for (final r in j['records'] as List) Summary.fromJson(r as Map<String, dynamic>)]);
  }

  /// The matching requests by host and by program. Each list disregards the
  /// filter's own choice in it, and the total disregards both.
  Future<Groups> groups(Filter filter) async {
    final j = await _json('GET', _uri('/groups', _query(filter)));
    List<Group> read(String list, String name) => [
      for (final g in (j[list] as List).cast<Map<String, dynamic>>()) Group(g[name] as String, g['count'] as int),
    ];
    return Groups(total: j['total'] as int, hosts: read('hosts', 'host'), apps: read('apps', 'app'));
  }

  Future<Detail> record(int id) async => Detail.fromJson(await _json('GET', _uri('/records/$id')));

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

  Future<bool> trustCertificate() async => (await _json('POST', _uri('/certificate/trust')))['trusted'] as bool;

  Future<void> shutdown() async => (await _send('POST', _uri('/shutdown'))).drain<void>();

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
