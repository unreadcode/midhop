import 'package:flutter/foundation.dart' show listEquals;

import 'check.dart';
import 'http_file.dart';
import 'kept_messages.dart';
import 'request_parts.dart';
import 'take.dart';

/// What was typed for a request so far, to go on with it later.
class Written {
  const Written({
    this.name = '',
    required this.method,
    required this.url,
    this.headers = '',
    this.body = '',
    this.variables = '',
    this.graphql = false,
    this.kind = '',
    this.socket = false,
    this.messages,
    this.http1 = false,
    this.takes = const [],
    this.checks = const [],
    this.query = const [],
    this.fields = const [],
    this.form = const [],
    this.captured = false,
    this.bodyKept = false,
    this.literal = false,
  });

  /// As it is in the fields, which may not be a request yet.
  final String name, method, url, headers, body;

  /// Those of a GraphQL query, which is the body then.
  final String variables;

  /// Whether it is one even while no body is chosen.
  final bool graphql;

  /// How the body is edited.
  final String kind;

  /// Whether it is a WebSocket as long as the address does not tell.
  final bool socket;

  /// Those that are kept with it. Without them, they are in the body.
  final List<KeptMessage>? messages;
  final bool http1;
  final List<Take> takes;
  final List<Check> checks;

  /// The rows of the tables, if some are turned off.
  final List<Pair> query, fields, form;

  /// Whether it started from a captured request, and has its body, which
  /// cannot be shown as text and is not in here.
  final bool captured, bodyKept;

  /// Whether the body came from elsewhere, so that no line in it may stand for
  /// a file.
  final bool literal;

  Written taking(List<Take> takes) => Written(
    name: name,
    method: method,
    url: url,
    headers: headers,
    body: body,
    variables: variables,
    graphql: graphql,
    kind: kind,
    socket: socket,
    messages: messages,
    http1: http1,
    takes: takes,
    checks: checks,
    query: query,
    fields: fields,
    form: form,
    captured: captured,
    bodyKept: bodyKept,
    literal: literal,
  );

  bool same(Written o) =>
      name == o.name &&
      method == o.method &&
      url == o.url &&
      headers == o.headers &&
      body == o.body &&
      variables == o.variables &&
      graphql == o.graphql &&
      kind == o.kind &&
      socket == o.socket &&
      listEquals(messages, o.messages) &&
      http1 == o.http1 &&
      captured == o.captured &&
      bodyKept == o.bodyKept &&
      literal == o.literal &&
      listEquals(takes, o.takes) &&
      listEquals(checks, o.checks) &&
      _rows(query) == _rows(o.query) &&
      _rows(fields) == _rows(o.fields) &&
      _rows(form) == _rows(o.form);

  static String _rows(List<Pair> pairs) => _pairs(pairs).toString();

  static List<Object> _pairs(List<Pair> pairs) => [
    for (final p in pairs) [p.name, p.value, p.on, if (p.file) true],
  ];

  static List<Pair> _readPairs(Object? j) => [
    for (final p in j as List? ?? const [])
      Pair((p as List)[0] as String, p[1] as String, on: p[2] as bool, file: p.length > 3),
  ];

  static List<List<String>> _takes(List<Take> takes) => [
    for (final t in takes) [t.name, t.path],
  ];

  static List<Take> _readTakes(Object? j) => [
    for (final t in j as List? ?? const []) Take((t as List)[0] as String, t[1] as String),
  ];

  static List<List<String>> _checks(List<Check> checks) => [
    for (final c in checks) [c.of.name, c.at, c.how.name, c.value],
  ];

  static List<Check> _readChecks(Object? j) => [
    for (final c in j as List? ?? const [])
      if (c case [final String of, final String at, final String how, final String value])
        if ((CheckOf.values.asNameMap()[of], CheckHow.values.asNameMap()[how]) case (final of?, final how?))
          Check(of, at, how, value),
  ];

  Map<String, Object> toJson() => {
    'name': name,
    'method': method,
    'url': url,
    'headers': headers,
    'body': body,
    if (variables.isNotEmpty) 'variables': variables,
    if (graphql) 'graphql': true,
    'kind': kind,
    if (socket) 'socket': true,
    if (messages case final all? when all.isNotEmpty || socket)
      'messages': [
        for (final m in all) [m.text, m.mark],
      ],
    'http1': http1,
    'takes': _takes(takes),
    'checks': _checks(checks),
    'query': _pairs(query),
    'fields': _pairs(fields),
    'form': _pairs(form),
    'captured': captured,
    'body_kept': bodyKept,
    'literal': literal,
  };

  factory Written.fromJson(Map<String, dynamic> j) => Written(
    name: j['name'] as String? ?? '',
    method: j['method'] as String,
    url: j['url'] as String,
    headers: j['headers'] as String? ?? '',
    body: j['body'] as String? ?? '',
    variables: j['variables'] as String? ?? '',
    graphql: j['graphql'] as bool? ?? false,
    kind: j['kind'] as String? ?? '',
    socket: j['socket'] as bool? ?? false,
    messages: switch (j['messages']) {
      final List all => [for (final m in all) KeptMessage((m as List)[0] as String, m[1] as String)],
      _ => null,
    },
    http1: j['http1'] as bool? ?? false,
    takes: _readTakes(j['takes']),
    checks: _readChecks(j['checks']),
    query: _readPairs(j['query']),
    fields: _readPairs(j['fields']),
    form: _readPairs(j['form']),
    captured: j['captured'] as bool? ?? false,
    bodyKept: j['body_kept'] as bool? ?? false,
    literal: j['literal'] as bool? ?? false,
  );
}

Map<String, Object> savedToJson(Saved r) => {
  'name': r.name,
  'method': r.method,
  'url': r.url,
  'headers': r.headers,
  'body': r.body,
  'http1': r.http1,
  'takes': Written._takes(r.takes),
  'checks': Written._checks(r.checks),
};

Saved savedFromJson(Map<String, dynamic> j) => Saved(
  name: j['name'] as String,
  method: j['method'] as String,
  url: j['url'] as String,
  headers: j['headers'] as String,
  body: j['body'] as String,
  http1: j['http1'] as bool,
  takes: Written._readTakes(j['takes']),
  checks: Written._readChecks(j['checks']),
  files: true,
);
