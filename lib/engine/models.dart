import 'package:flutter/foundation.dart' show listEquals, mapEquals;
import 'dart:convert';
import 'dart:typed_data';

import 'condition.dart';
import 'format.dart';

/// The steps to a new connection to the server. A step that was not needed
/// took no time.
class Setup {
  const Setup({
    required this.at,
    this.dns = Duration.zero,
    this.connect = Duration.zero,
    this.tunnel = Duration.zero,
    this.tls = Duration.zero,
  });

  static Setup? of(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    Duration time(String name) => Duration(microseconds: json[name] as int? ?? 0);
    return Setup(
      at: time('at_us'),
      dns: time('dns_us'),
      connect: time('connect_us'),
      tunnel: time('tunnel_us'),
      tls: time('tls_us'),
    );
  }

  /// Counted from the start of the request; less than zero if the client had
  /// asked for the connection before.
  final Duration at;

  /// [tunnel] is until the upstream proxy agreed to pass everything on.
  final Duration dns, connect, tunnel, tls;

  bool get before => at < Duration.zero;
  Duration get total => dns + connect + tunnel + tls;

  /// The part of the time to the first byte that is left for the server.
  Duration waited(Duration firstByte) {
    if (before) return firstByte;
    final left = firstByte - total;
    return left < Duration.zero ? Duration.zero : left;
  }

  @override
  bool operator ==(Object other) =>
      other is Setup &&
      (at, dns, connect, tunnel, tls) == (other.at, other.dns, other.connect, other.tunnel, other.tls);

  @override
  int get hashCode => Object.hash(at, dns, connect, tunnel, tls);
}

/// One row of the request list.
class Summary {
  Summary.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      start = j['start_ms'] as int? ?? 0,
      kind = j['kind'] as String,
      method = j['method'] as String? ?? '',
      url = j['url'] as String,
      op = j['op'] as String? ?? '',
      changed = j['changed'] as bool? ?? false,
      marked = j['marked'] as bool? ?? false,
      status = j['status'] as int? ?? 0,
      grpc = j['grpc'] as int? ?? 0,
      fault = j['fault'] as String? ?? '',
      faultText = j['fault_text'] as String? ?? '',
      type = j['type'] as String? ?? '',
      size = j['resp_size'] as int,
      firstByte = Duration(microseconds: j['first_byte_us'] as int? ?? 0),
      duration = Duration(microseconds: j['duration_us'] as int),
      setup = Setup.of(j['setup']),
      done = j['done'] as bool,
      error = j['error'] as String? ?? '',
      app = j['app'] as String? ?? '',
      held = j['held'] as bool? ?? false,
      server = j['server'] as String? ?? '',
      via = j['via'] as bool? ?? false;

  final int id;

  /// Unix time in milliseconds.
  final int start;
  final String kind;
  final String method;
  final String url;

  /// What a GraphQL or JSON-RPC request asks for, or empty.
  final String op;
  final int status;

  /// The status of a gRPC, gRPC-Web or Connect call that failed, for which HTTP
  /// mostly has 200, or 0.
  final int grpc;

  /// "failed" or "partial" if GraphQL or JSON-RPC reported errors, for which
  /// HTTP has 200, too, and the first of them.
  final String fault, faultText;
  final String type;
  final int size;
  final Duration firstByte;
  final Duration duration;

  /// How the connection to the server came about, if it was made for this.
  final Setup? setup;
  final bool done;
  final String error;

  /// The program that asked, or empty.
  final String app;

  /// By a rule.
  final bool changed;

  /// By the user.
  final bool marked;

  /// Waits at a breakpoint.
  final bool held;

  /// The address that was connected to. Unknown behind an upstream proxy.
  final String server;
  final bool via;

  late final _all = (
    (id, kind, method, url, status, type, size, firstByte, duration, done),
    (error, app, changed, marked, held, server, via, grpc, op, start, setup),
    (fault, faultText),
  );

  @override
  bool operator ==(Object other) => other is Summary && other._all == _all;

  @override
  int get hashCode => id;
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
      data = base64.decode(j['data'] as String? ?? ''),
      call = j['call'] == null ? null : Call.fromJson(j['call'] as Map<String, dynamic>);

  /// Since the request started; negative if unknown.
  final Duration at;
  final bool fromClient;

  /// Of the WebSocket frame, or 0 for an event.
  final int opcode;
  final String event, id;

  /// Of the whole message. [data] is only its start if this is larger.
  final int size;
  final Uint8List data;

  /// Set if GraphQL is spoken over the WebSocket.
  final Call? call;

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

/// What a message of GraphQL over a WebSocket is about.
class Call {
  Call.fromJson(Map<String, dynamic> j)
    : type = j['type'] as String,
      id = j['id'] as String? ?? '',
      name = j['name'] as String? ?? '',
      fault = j['fault'] == null ? null : Fault.fromJson(j['fault'] as Map<String, dynamic>);

  /// Such as "subscribe" or "next".
  final String type;

  /// Of the operation. The name is like "subscription OnMessage"; it is empty
  /// if the message that started the operation is not known.
  final String id, name;

  /// The errors that the message reports.
  final Fault? fault;
}

/// What a rule does. The names are the engine's.
enum RuleKind {
  local('map_local'),
  remote('map_remote'),
  block('block'),
  slow('slow'),
  noCache('no_cache'),
  header('header'),
  body('body'),
  script('script'),
  pause('breakpoint');

  const RuleKind(this.wire);
  final String wire;
}

/// Changes chosen requests or their answers.
class Rule {
  Rule({
    this.name = '',
    this.on = true,
    this.kind = RuleKind.local,
    this.method = '',
    this.url = '',
    this.file = '',
    this.status = 0,
    this.type = '',
    this.to = '',
    this.delay = 0,
    this.rate = 0,
    this.response = false,
    String? op,
    this.field = '',
    this.value = '',
    this.find = '',
    this.regexp = false,
    String? script,
  }) : op = op ?? (kind == RuleKind.pause ? 'request' : 'set'),
       script = script ?? (kind == RuleKind.script ? _template : '');

  /// What a new script starts with. It changes nothing yet.
  static const _template = '''
function onRequest(request) {
  // request.headers.set('X-Debug', '1');
}

function onResponse(response, request) {
  // const data = JSON.parse(response.body);
  // data.name = 'test';
  // response.body = JSON.stringify(data);
}
''';

  Rule.fromJson(Map<String, dynamic> j)
    : name = j['name'] as String? ?? '',
      on = j['on'] as bool? ?? false,
      kind = RuleKind.values.firstWhere((k) => k.wire == j['kind']),
      method = j['method'] as String? ?? '',
      url = j['url'] as String? ?? '',
      file = j['file'] as String? ?? '',
      status = j['status'] as int? ?? 0,
      type = j['type'] as String? ?? '',
      to = j['to'] as String? ?? '',
      delay = j['delay_ms'] as int? ?? 0,
      rate = j['rate_kbs'] as int? ?? 0,
      response = j['response'] as bool? ?? false,
      op = j['op'] as String? ?? 'set',
      field = j['field'] as String? ?? '',
      value = j['value'] as String? ?? '',
      find = j['find'] as String? ?? '',
      regexp = j['regexp'] as bool? ?? false,
      script = j['script'] as String? ?? '';

  String name, method, url;
  bool on;

  final RuleKind kind;

  /// To answer from [file], with [status] and [type] if they are given. 0 is
  /// 200 there, and hangs up for a rule that blocks.
  String file, type;
  int status;

  /// The address to send to instead.
  String to;

  /// In milliseconds, and in kB per second or 0 for no limit.
  int delay, rate;

  /// To change the response, not the request.
  bool response;

  /// "set", "add" or "remove", or for a breakpoint "request", "response" or
  /// "both".
  String op;
  String field, value;

  /// What [value] takes the place of in the content. Empty for all of it.
  String find;
  bool regexp;

  /// JavaScript with a function onRequest, onResponse or both.
  String script;

  Map<String, dynamic> toJson() => {
    'name': name,
    'on': on,
    'kind': kind.wire,
    'method': method,
    'url': url,
    ...switch (kind) {
      RuleKind.local => {'file': file, 'status': status, 'type': type},
      RuleKind.remote => {'to': to},
      RuleKind.block => {'status': status},
      RuleKind.slow => {'delay_ms': delay, 'rate_kbs': rate},
      RuleKind.noCache => const {},
      RuleKind.body => {'response': response, 'find': find, 'regexp': regexp, 'value': value},
      RuleKind.script => {'script': script},
      RuleKind.pause => {'op': op},
      RuleKind.header => {'response': response, 'op': op, 'field': field, 'value': op == 'remove' ? '' : value},
    },
  };
}

class Settings {
  Settings({
    required this.upstream,
    required this.passthrough,
    this.clientCerts = const [],
    this.reverse = const [],
    this.keepSession = false,
  });

  Settings.fromJson(Map<String, dynamic> j)
    : upstream = j['upstream'] as String,
      passthrough = (j['passthrough'] as List? ?? const []).cast<String>(),
      clientCerts = [
        for (final c in j['client_certs'] as List? ?? const []) ClientCert.fromJson(c as Map<String, dynamic>),
      ],
      reverse = [for (final r in j['reverse'] as List? ?? const []) Reverse.fromJson(r as Map<String, dynamic>)],
      keepSession = j['keep_session'] as bool? ?? false;

  /// "auto", "direct" or an address.
  final String upstream;
  final List<String> passthrough;

  /// For servers that ask who the client is.
  final List<ClientCert> clientCerts;

  /// Ports of this machine that stand for a server.
  final List<Reverse> reverse;

  /// Whether the requests are still there after the user quits the app.
  final bool keepSession;

  Settings copyWith({List<String>? passthrough}) => Settings(
    upstream: upstream,
    passthrough: passthrough ?? this.passthrough,
    clientCerts: clientCerts,
    reverse: reverse,
    keepSession: keepSession,
  );

  Map<String, dynamic> toJson() => {
    'upstream': upstream,
    'passthrough': passthrough,
    'client_certs': clientCerts,
    'reverse': reverse,
    'keep_session': keepSession,
  };
}

/// What is sent to [port] on this machine goes to the server [to].
class Reverse {
  Reverse({this.port = 0, this.to = '', this.problem = ''});

  Reverse.fromJson(Map<String, dynamic> j)
    : port = j['port'] as int,
      to = j['to'] as String,
      problem = j['problem'] as String? ?? '';

  final int port;
  final String to;

  /// Why it does not work at the moment, or empty.
  final String problem;

  Map<String, dynamic> toJson() => {'port': port, 'to': to};
}

/// What the engine shows to [host] and its subdomains. Only the paths are
/// kept, not the key.
class ClientCert {
  ClientCert({this.host = '', this.cert = '', this.key = ''});

  ClientCert.fromJson(Map<String, dynamic> j)
    : host = j['host'] as String,
      cert = j['cert'] as String,
      key = j['key'] as String? ?? '';

  final String host, cert;

  /// Empty if [cert] holds the key, too.
  final String key;

  Map<String, dynamic> toJson() => {'host': host, 'cert': cert, 'key': key};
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

/// What an answer says that went wrong, although HTTP calls it a success.
class Fault {
  Fault.fromJson(Map<String, dynamic> j)
    : kind = j['kind'] as String,
      partial = j['partial'] as bool? ?? false,
      count = j['count'] as int,
      errors = [
        for (final e in (j['errors'] as List).cast<Map<String, dynamic>>())
          (message: e['message'] as String? ?? '', path: e['path'] as String? ?? '', code: e['code'] as String? ?? ''),
      ];

  /// "GraphQL" or "JSON-RPC".
  final String kind;

  /// Some of what was asked for is there.
  final bool partial;

  /// Of all errors, of which [errors] has the first.
  final int count;
  final List<({String message, String path, String code})> errors;
}

/// Everything about one request except its bodies.
class Detail {
  Detail.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      kind = j['kind'] as String,
      method = j['method'] as String? ?? '',
      url = j['url'] as String,
      op = j['op'] as String? ?? '',
      app = j['app'] as String? ?? '',
      appPath = j['app_path'] as String? ?? '',
      proto = j['proto'] as String? ?? '',
      server = j['server'] as String? ?? '',
      via = j['via'] as String? ?? '',
      pid = j['pid'] as int? ?? 0,
      client = j['client'] as String? ?? '',
      status = j['status'] as int? ?? 0,
      requestHeader = j['req_header'] as String? ?? '',
      responseHeader = (j['resp_header'] as String? ?? '') + (j['resp_trailer'] as String? ?? ''),
      error = j['error'] as String? ?? '',
      done = j['done'] as bool,
      writable = j['writable'] as bool? ?? false,
      firstByte = Duration(microseconds: j['first_byte_us'] as int? ?? 0),
      duration = Duration(microseconds: j['duration_us'] as int),
      setup = Setup.of(j['setup']),
      reused = j['reused'] as bool? ?? false,
      request = BodyInfo.fromJson(j['req'] as Map<String, dynamic>),
      response = BodyInfo.fromJson(j['resp'] as Map<String, dynamic>),
      rules = (j['rules'] as List? ?? const []).cast<String>(),
      sentTo = j['sent_to'] as String? ?? '',
      fault = j['fault'] == null ? null : Fault.fromJson(j['fault'] as Map<String, dynamic>),
      grpc = switch (j['call']) {
        {'code': final int code} && final Map<String, dynamic> call => (code, call['message'] as String? ?? ''),
        _ => grpcStatus((j['resp_header'] as String? ?? '') + (j['resp_trailer'] as String? ?? '')),
      },
      note = j['note'] as String? ?? '',
      log = j['log'] as String? ?? '',
      held = j['held'] as String? ?? '',
      start = DateTime.tryParse(j['start'] as String? ?? '')?.toLocal(),
      link = j['link'] == null ? null : Link.fromJson(j['link'] as Map<String, dynamic>);

  final int id;
  final String kind;
  final String method;
  final String url;
  final String op;
  final String app;
  final String appPath;
  final String proto;

  /// The address that was connected to, or that of the upstream proxy.
  final String server, via;

  /// The process of [app], and the address that the request came from.
  final int pid;
  final String client;
  final int status;

  /// What GraphQL or JSON-RPC says that went wrong.
  final Fault? fault;

  /// How a call of gRPC, gRPC-Web or Connect ended, and what the server said
  /// about it.
  final (int, String)? grpc;
  final String requestHeader;
  final String responseHeader;
  final String error;
  final bool done;

  /// It is a WebSocket that takes messages from here.
  final bool writable;
  final Duration firstByte;

  /// How the connection to the server came about, or whether it was there.
  final Setup? setup;
  final bool reused;
  final Duration duration;
  final BodyInfo request;
  final BodyInfo response;

  /// The names of the rules that changed it.
  final List<String> rules;

  /// The address that a rule put in place of [url], or empty.
  final String sentTo;

  /// Why a rule could not do its work, or empty.
  final String note;

  /// What scripts wrote to the console, one line each.
  final String log;

  /// "request" or "response" while it waits at a breakpoint, or empty.
  final String held;
  final DateTime? start;
  final Link? link;
}

/// The connection that a request came on, and the one it went out on.
class Link {
  Link.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      at = DateTime.tryParse(j['at'] as String? ?? '')?.toLocal(),
      local = j['local'] as String? ?? '',
      out = j['out'] as String? ?? '',
      tls = j['tls'] == null ? null : Tls.fromJson(j['tls'] as Map<String, dynamic>);

  final int id;
  final DateTime? at;

  /// Where the client connected to, and this end of the way to the server.
  final String local, out;
  final Tls? tls;
}

class Tls {
  Tls.fromJson(Map<String, dynamic> j)
    : sni = j['sni'] as String? ?? '',
      alpn = (j['alpn'] as List? ?? const []).cast<String>(),
      ciphers = (j['ciphers'] as List? ?? const []).cast<String>(),
      clientVersion = j['client_version'] as String? ?? '',
      clientCipher = j['client_cipher'] as String? ?? '',
      version = j['version'] as String? ?? '',
      cipher = j['cipher'] as String? ?? '',
      proto = j['proto'] as String? ?? '',
      asked = j['asked'] as bool? ?? false,
      sent = j['sent'] as String? ?? '',
      cert = j['cert'] == null ? null : Cert.fromJson(j['cert'] as Map<String, dynamic>);

  /// What the client offered.
  final String sni;
  final List<String> alpn, ciphers;

  /// Agreed on with the client, and with the server.
  final String clientVersion, clientCipher;
  final String version, cipher, proto;
  final Cert? cert;

  /// Whether the server asked for a client certificate, and the subject of
  /// the one it got.
  final bool asked;
  final String sent;
}

/// The certificate of the server.
class Cert {
  Cert.fromJson(Map<String, dynamic> j)
    : subject = CertName.fromJson(j['subject'] as Map<String, dynamic>),
      issuer = CertName.fromJson(j['issuer'] as Map<String, dynamic>),
      names = (j['names'] as List? ?? const []).cast<String>(),
      from = DateTime.tryParse(j['not_before'] as String? ?? '')?.toLocal(),
      until = DateTime.tryParse(j['not_after'] as String? ?? '')?.toLocal(),
      serial = j['serial'] as String? ?? '',
      algorithm = j['algorithm'] as String? ?? '',
      sha256 = j['sha256'] as String? ?? '';

  final CertName subject, issuer;
  final List<String> names;
  final DateTime? from, until;
  final String serial, algorithm, sha256;
}

class CertName {
  CertName.fromJson(Map<String, dynamic> j)
    : common = j['cn'] as String? ?? '',
      country = j['c'] as String? ?? '',
      state = j['st'] as String? ?? '',
      locality = j['l'] as String? ?? '',
      org = j['o'] as String? ?? '',
      unit = j['ou'] as String? ?? '';

  final String common, country, state, locality, org, unit;
}

/// A release that is newer than this app.
class Release {
  const Release(this.version, this.page);
  final String version;

  /// Where to read about it and download it.
  final String page;
}

class EngineStatus {
  EngineStatus.fromJson(Map<String, dynamic> j)
    : _all = '$j',
      protocol = j['protocol'] as int,
      version = j['version'] as String? ?? '',
      managed = j['managed'] as bool,
      address = j['addr'] as String,
      shared = j['shared'] as String? ?? '',
      upstream = j['upstream'] as String,
      upstreamDown = j['upstream_down'] as bool? ?? false,
      restored = j['restored'] as int? ?? 0,
      paused = j['paused'] as bool? ?? false,
      held = j['held'] as int? ?? 0,
      systemProxy = j['system_proxy'] as String;

  final int protocol;

  /// The release, such as "v0.1.0", or "dev".
  final String version;

  /// Started by this app, which therefore also stops it.
  final bool managed;
  final String address;

  /// Where other devices reach the engine, or "" if they cannot.
  final String shared;
  final String upstream;

  /// The upstream proxy itself does not answer.
  final bool upstreamDown;

  /// How many requests a crashed engine left behind.
  final int restored;

  /// Requests pass without being recorded.
  final bool paused;

  /// Changes whenever the messages at breakpoints do.
  final int held;

  /// "off", "on" or "lost".
  final String systemProxy;

  final String _all;

  @override
  bool operator ==(Object other) => other is EngineStatus && other._all == _all;

  @override
  int get hashCode => _all.hashCode;
}

/// A message that waits at a breakpoint.
class Held {
  Held.fromJson(Map<String, dynamic> j)
    : id = j['id'] as int,
      record = j['record'] as int,
      response = j['response'] as bool,
      method = j['method'] as String,
      url = j['url'] as String,
      status = j['status'] as int? ?? 0,
      header = j['header'] as String,
      size = j['size'] as int,
      bodyless = j['bodyless'] as bool? ?? false;

  final int id;

  /// The request in the list, or 0 if it is not recorded.
  final int record;
  final bool response;
  final String method, url;
  final int status;
  final String header;
  final int size;

  /// It cannot have content.
  final bool bodyless;
}

class Page {
  Page(this.total, this.records, {this.searching = false, this.index = -1});
  final int total;
  final List<Summary> records;

  /// More may turn up, because the content is still being searched.
  final bool searching;

  /// Where the record that was asked for stands in the whole list, or -1.
  final int index;
}

/// How many requests went to one host or came from one program.
class Group {
  Group(this.name, this.count, {this.path = '', this.hosts = const [], this.alone = false, this.more = false});
  final String name;
  final int count;

  /// Where the program is, if this is one.
  final String path;

  /// Where a program sent its requests.
  final List<Group> hosts;

  /// Whether some of the requests to a host came from no known program.
  final bool alone;

  /// Whether a host or a path has paths below it.
  final bool more;

  @override
  bool operator ==(Object other) =>
      other is Group &&
      other.name == name &&
      other.count == count &&
      other.path == path &&
      other.alone == alone &&
      other.more == more &&
      listEquals(other.hosts, hosts);

  @override
  int get hashCode => Object.hash(name, count, path);
}

/// What is directly below a host or a path, and how many more there are.
class Level {
  const Level(this.paths, [this.rest = 0]);
  final List<Group> paths;
  final int rest;

  @override
  bool operator ==(Object other) => other is Level && other.rest == rest && listEquals(other.paths, paths);

  @override
  int get hashCode => Object.hash(paths.length, rest);
}

class Groups {
  const Groups({
    this.total = 0,
    this.marked = 0,
    this.bytes = 0,
    this.hosts = const [],
    this.apps = const [],
    this.levels = const {},
  });
  final int total, marked;

  /// The size of all responses in the list.
  final int bytes;
  final List<Group> hosts;
  final List<Group> apps;

  /// The open hosts and paths, such as "a.test/v1".
  final Map<String, Level> levels;

  @override
  bool operator ==(Object other) =>
      other is Groups &&
      other.total == total &&
      other.marked == marked &&
      other.bytes == bytes &&
      listEquals(other.hosts, hosts) &&
      listEquals(other.apps, apps) &&
      mapEquals(other.levels, levels);

  @override
  int get hashCode => Object.hash(total, marked, hosts.length, apps.length);
}

/// What [Filter.only] can name. A request has to be one of the chosen kinds in
/// each group that has any.
const kinds = [
  ['http', 'https', 'ws', 'sse'],
  ['h1', 'h2'],
  ['json', 'xml', 'text', 'html', 'js', 'image', 'media', 'binary'],
  ['1xx', '2xx', '3xx', '4xx', '5xx', 'error'],
];

class Filter {
  const Filter({
    this.where = const [],
    this.only = '',
    this.host = '',
    this.path = '',
    this.app = '',
    this.after = 0,
    this.marked = false,
    this.sort = '',
  });

  /// Conditions that all must hold. Only ones that count.
  final List<Condition> where;

  /// Kinds of requests with commas between them, see [kinds]. Empty for all.
  final String only;

  /// With the port, or empty.
  final String host;

  /// A path on [host] with everything below it, or empty.
  final String path;

  /// The name of a program, or empty.
  final String app;

  /// Hides records up to this ID.
  final int after;

  /// Marked records only, those before [after] included.
  final bool marked;

  /// A column, with "-" in front for descending order. Empty for the order of
  /// arrival.
  final String sort;

  @override
  bool operator ==(Object other) =>
      other is Filter &&
      listEquals(other.where, where) &&
      (other.only, other.host, other.path, other.app, other.after, other.marked, other.sort) ==
          (only, host, path, app, after, marked, sort);

  @override
  int get hashCode => Object.hash(where.length, only, host, path, app, after, marked, sort);

  bool get isActive => where.isNotEmpty || only.isNotEmpty || host.isNotEmpty || app.isNotEmpty || marked;

  /// Another host drops the path.
  Filter copyWith({
    List<Condition>? where,
    String? only,
    String? host,
    String? path,
    String? app,
    int? after,
    bool? marked,
    String? sort,
  }) => Filter(
    where: where ?? this.where,
    only: only ?? this.only,
    host: host ?? this.host,
    path: path ?? (host == null ? this.path : ''),
    app: app ?? this.app,
    after: after ?? this.after,
    marked: marked ?? this.marked,
    sort: sort ?? this.sort,
  );
}

/// A phone or the like that uses the shared address, and how far it got.
class Device {
  Device.fromJson(Map<String, dynamic> j)
    : ip = j['ip'] as String,
      name = j['name'] as String,
      proxied = j['proxied'] as bool,
      https = j['https'] as bool,
      refused = j['refused'] as String;

  /// The kind of device, or "" if it is not known.
  final String ip, name;

  /// Whether it uses the proxy, and has accepted the certificate.
  final bool proxied, https;

  /// The last host for which it did not accept the certificate, or "".
  final String refused;
}
