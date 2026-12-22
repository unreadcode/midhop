import 'dart:convert';
import 'dart:typed_data';

/// One row of the request list.
class Summary {
  Summary.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      kind = j['kind'] as String,
      method = j['method'] as String? ?? '',
      url = j['url'] as String,
      status = j['status'] as int? ?? 0,
      type = j['type'] as String? ?? '',
      size = j['resp_size'] as int,
      firstByte = Duration(microseconds: j['first_byte_us'] as int? ?? 0),
      duration = Duration(microseconds: j['duration_us'] as int),
      done = j['done'] as bool,
      error = j['error'] as String? ?? '',
      app = j['app'] as String? ?? '';

  final int id;
  final String kind;
  final String method;
  final String url;
  final int status;
  final String type;
  final int size;
  final Duration firstByte;
  final Duration duration;
  final bool done;
  final String error;

  /// The program that asked, or empty.
  final String app;
}

/// What was kept of a request or response body.
class BodyInfo {
  const BodyInfo({required this.size, required this.stored, this.truncated = ''});

  BodyInfo.fromJson(Map<String, dynamic> j)
    : size = j['size'] as int,
      stored = j['stored'] as int,
      truncated = j['truncated'] as String? ?? '';

  final int size;
  final int stored;

  /// "limit", "queue" or empty.
  final String truncated;
}

/// A server-sent event, or a WebSocket message.
class Message {
  Message.fromJson(Map<String, dynamic> j)
    : at = Duration(microseconds: j['at_us'] as int),
      fromClient = j['client'] as bool? ?? false,
      opcode = j['op'] as int? ?? 0,
      event = j['event'] as String? ?? '',
      id = j['id'] as String? ?? '',
      size = j['size'] as int,
      data = base64.decode(j['data'] as String? ?? '');

  /// Since the request started; negative if unknown.
  final Duration at;
  final bool fromClient;

  /// Of the WebSocket frame, or 0 for an event.
  final int opcode;
  final String event, id;

  /// Of the whole message. [data] is only its start if this is larger.
  final int size;
  final Uint8List data;

  String get kind => switch (opcode) {
    0 => event.isEmpty ? 'message' : event,
    1 => 'text',
    2 => 'binary',
    8 => 'close',
    9 => 'ping',
    10 => 'pong',
    _ => '$opcode',
  };
}

/// Answers requests from a file, or changes a header field.
class Rule {
  Rule({
    this.name = '',
    this.on = true,
    this.local = true,
    this.method = '',
    this.url = '',
    this.file = '',
    this.status = 0,
    this.type = '',
    this.response = false,
    this.op = 'set',
    this.field = '',
    this.value = '',
  });

  Rule.fromJson(Map<String, dynamic> j)
    : name = j['name'] as String? ?? '',
      on = j['on'] as bool? ?? false,
      local = j['kind'] == 'map_local',
      method = j['method'] as String? ?? '',
      url = j['url'] as String? ?? '',
      file = j['file'] as String? ?? '',
      status = j['status'] as int? ?? 0,
      type = j['type'] as String? ?? '',
      response = j['response'] as bool? ?? false,
      op = j['op'] as String? ?? 'set',
      field = j['field'] as String? ?? '',
      value = j['value'] as String? ?? '';

  String name, method, url;
  bool on;

  /// Whether it answers from [file]. Otherwise it changes [field].
  final bool local;
  String file, type;
  int status;
  bool response;

  /// "set", "add" or "remove".
  String op;
  String field, value;

  Map<String, dynamic> toJson() => {
    'name': name,
    'on': on,
    'kind': local ? 'map_local' : 'header',
    'method': method,
    'url': url,
    if (local) ...{
      'file': file,
      'status': status,
      'type': type,
    } else ...{
      'response': response,
      'op': op,
      'field': field,
      'value': op == 'remove' ? '' : value,
    },
  };
}

class Settings {
  Settings({required this.upstream, required this.passthrough});

  Settings.fromJson(Map<String, dynamic> j)
    : upstream = j['upstream'] as String,
      passthrough = (j['passthrough'] as List? ?? const []).cast<String>();

  /// "auto", "direct" or an address.
  final String upstream;
  final List<String> passthrough;

  Map<String, dynamic> toJson() => {'upstream': upstream, 'passthrough': passthrough};
}

class Certificate {
  Certificate.fromJson(Map<String, dynamic> j)
    : path = j['path'] as String,
      fingerprint = j['fingerprint'] as String,
      expires = DateTime.parse(j['expires'] as String),
      trusted = j['trusted'] as bool;

  final String path, fingerprint;
  final DateTime expires;
  final bool trusted;
}

/// Everything about one request except its bodies.
class Detail {
  Detail.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      kind = j['kind'] as String,
      method = j['method'] as String? ?? '',
      url = j['url'] as String,
      app = j['app'] as String? ?? '',
      appPath = j['app_path'] as String? ?? '',
      proto = j['proto'] as String? ?? '',
      status = j['status'] as int? ?? 0,
      requestHeader = j['req_header'] as String? ?? '',
      responseHeader = (j['resp_header'] as String? ?? '') + (j['resp_trailer'] as String? ?? ''),
      error = j['error'] as String? ?? '',
      done = j['done'] as bool,
      firstByte = Duration(microseconds: j['first_byte_us'] as int? ?? 0),
      duration = Duration(microseconds: j['duration_us'] as int),
      request = BodyInfo.fromJson(j['req'] as Map<String, dynamic>),
      response = BodyInfo.fromJson(j['resp'] as Map<String, dynamic>),
      rules = (j['rules'] as List? ?? const []).cast<String>();

  final int id;
  final String kind;
  final String method;
  final String url;
  final String app;
  final String appPath;
  final String proto;
  final int status;
  final String requestHeader;
  final String responseHeader;
  final String error;
  final bool done;
  final Duration firstByte;
  final Duration duration;
  final BodyInfo request;
  final BodyInfo response;

  /// The names of the rules that changed it.
  final List<String> rules;
}

class EngineStatus {
  EngineStatus.fromJson(Map<String, dynamic> j)
    : protocol = j['protocol'] as int,
      managed = j['managed'] as bool,
      address = j['addr'] as String,
      upstream = j['upstream'] as String,
      upstreamDown = j['upstream_down'] as bool? ?? false,
      restored = j['restored'] as int? ?? 0,
      systemProxy = j['system_proxy'] as String;

  final int protocol;

  /// Started by this app, which therefore also stops it.
  final bool managed;
  final String address;
  final String upstream;

  /// The upstream proxy itself does not answer.
  final bool upstreamDown;

  /// How many requests a crashed engine left behind.
  final int restored;

  /// "off", "on" or "lost".
  final String systemProxy;
}

class Page {
  Page(this.total, this.records);
  final int total;
  final List<Summary> records;
}

/// How many requests went to one host or came from one program.
class Group {
  Group(this.name, this.count);
  final String name;
  final int count;
}

class Groups {
  const Groups({this.total = 0, this.hosts = const [], this.apps = const []});
  final int total;
  final List<Group> hosts;
  final List<Group> apps;
}

class Filter {
  const Filter({this.query = '', this.only = '', this.host = '', this.app = '', this.after = 0});

  final String query;

  /// "json", "stream", "error" or empty.
  final String only;

  /// With the port, or empty.
  final String host;

  /// The name of a program, or empty.
  final String app;

  /// Hides records up to this ID.
  final int after;

  bool get isActive => query.trim().isNotEmpty || only.isNotEmpty || host.isNotEmpty || app.isNotEmpty;

  Filter copyWith({String? query, String? only, String? host, String? app, int? after}) => Filter(
    query: query ?? this.query,
    only: only ?? this.only,
    host: host ?? this.host,
    app: app ?? this.app,
    after: after ?? this.after,
  );
}
