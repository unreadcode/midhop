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
      error = j['error'] as String? ?? '';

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
}

/// What was kept of a request or response body.
class BodyInfo {
  BodyInfo.fromJson(Map<String, dynamic> j)
    : size = j['size'] as int,
      stored = j['stored'] as int,
      truncated = j['truncated'] as String? ?? '';

  final int size;
  final int stored;

  /// "limit", "queue" or empty.
  final String truncated;
}

/// A WebSocket frame, without its payload.
class Frame {
  Frame.fromJson(Map<String, dynamic> j)
    : at = Duration(microseconds: j['t'] as int),
      fromClient = j['client'] as bool,
      opcode = j['op'] as int,
      length = j['len'] as int;

  final Duration at;
  final bool fromClient;
  final int opcode;
  final int length;

  String get kind => switch (opcode) {
    0 => 'continuation',
    1 => 'text',
    2 => 'binary',
    8 => 'close',
    9 => 'ping',
    10 => 'pong',
    _ => '$opcode',
  };
}

/// Everything about one request except its bodies.
class Detail {
  Detail.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      kind = j['kind'] as String,
      method = j['method'] as String? ?? '',
      url = j['url'] as String,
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
      frames = [for (final f in j['frames'] as List? ?? const []) Frame.fromJson(f as Map<String, dynamic>)];

  final int id;
  final String kind;
  final String method;
  final String url;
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
  final List<Frame> frames;
}

class EngineStatus {
  EngineStatus.fromJson(Map<String, dynamic> j)
    : protocol = j['protocol'] as int,
      managed = j['managed'] as bool,
      address = j['addr'] as String,
      upstream = j['upstream'] as String,
      systemProxy = j['system_proxy'] as String;

  final int protocol;

  /// Started by this app, which therefore also stops it.
  final bool managed;
  final String address;
  final String upstream;

  /// "off", "on" or "lost".
  final String systemProxy;
}

class Page {
  Page(this.total, this.records);
  final int total;
  final List<Summary> records;
}

/// How many requests went to one host.
class HostCount {
  HostCount(this.host, this.count);
  final String host;
  final int count;
}

class Filter {
  const Filter({this.query = '', this.only = '', this.host = '', this.after = 0});

  final String query;

  /// "json", "stream", "error" or empty.
  final String only;

  /// With the port, or empty.
  final String host;

  /// Hides records up to this ID.
  final int after;

  bool get isActive => query.trim().isNotEmpty || only.isNotEmpty || host.isNotEmpty;

  Filter copyWith({String? query, String? only, String? host, int? after}) =>
      Filter(query: query ?? this.query, only: only ?? this.only, host: host ?? this.host, after: after ?? this.after);
}
