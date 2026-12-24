import 'dart:convert';
import 'dart:io';

import 'environments.dart';
import 'graphql_request.dart';
import 'http_file.dart';
import 'imported.dart';
import 'request_parts.dart';
import 'take.dart';
import 'upload.dart';

/// Requests that Postman kept, with its folders side by side: a group here
/// has none within.
class Postman extends Imported {
  Postman._(super.name);

  /// Reads an export. Files without a whole path are looked for in
  /// [directory].
  factory Postman.parse(String text, {String directory = ''}) {
    Object? json;
    try {
      json = jsonDecode(text.startsWith('\ufeff') ? text.substring(1) : text);
    } on FormatException {
      throw NotImportable();
    }
    if (json case {'collection': final Map<String, dynamic> inner}) json = inner; // as its API answers
    if (json is! Map<String, dynamic>) throw NotImportable();
    final info = json['info'], scope = json['_postman_variable_scope'];
    if (scope == 'environment' || scope == 'globals') {
      final out = Postman._(_text(json['name']))
        ..isEnvironment = true
        ..isGlobal = scope == 'globals';
      return out..variables.addAll(out._values(json['values']));
    }
    if (info is! Map || json['item'] is! List) throw NotImportable();
    final out = Postman._(_text(info['name']));
    out.variables.addAll(out._values(json['variable']));
    out._folder(json, [if (out.name.trim().isEmpty) 'Postman' else out.name.trim()], null, const {}, directory);
    return out;
  }

  static String _text(Object? v) => switch (v) {
    null => '',
    final String s => s,
    num() || bool() => '$v',
    _ => jsonEncode(v),
  };

  static List<Map<String, dynamic>> _maps(Object? v) => [
    if (v is List)
      for (final m in v)
        if (m is Map<String, dynamic>) m,
  ];

  static bool _on(Map<String, dynamic> m) => m['disabled'] != true && m['enabled'] != false;

  Map<String, String> _values(Object? list) {
    final out = <String, String>{};
    for (final v in _maps(list).where(_on)) {
      final name = Imported.variableName(_text(v['key'] ?? v['id'])), value = _text(v['value']);
      if (name.isEmpty || value.isEmpty) continue; // to be asked for
      Environments.isVariable(name) ? out[name] = _known(value) : miss(LeftOut.variable, name);
    }
    return out;
  }

  static final _use = RegExp(r'\{\{([^{}]+)\}\}');
  static const _dynamic = {r'$guid', r'$timestamp', r'$isoTimestamp', r'$randomInt'};

  /// A text with the variables by the names that they have here.
  String _known(String text) => text.replaceAllMapped(_use, (m) {
    final name = m[1]!.trim();
    if (!name.startsWith(r'$')) return '{{${Imported.variableName(name)}}}';
    if (name == r'$randomUUID') return r'{{$guid}}';
    if (!_dynamic.contains(name)) miss(LeftOut.variable, name);
    return '{{$name}}';
  });

  void _folder(
    Map<String, dynamic> folder,
    List<String> path,
    Map<String, dynamic>? auth,
    Map<String, String> variables,
    String directory,
  ) {
    if (folder['auth'] case final Map<String, dynamic> own) auth = own;
    // Those of the collection are for all of them.
    if (path.length > 1) variables = {...variables, ..._values(folder['variable'])};
    if (_script(folder).$2) miss(LeftOut.script, path.join(' / '));
    final group = ImportedGroup(path, variables);
    groups.add(group);
    for (final item in _maps(folder['item'])) {
      final name = _text(item['name']).trim();
      if (item['item'] is List) {
        _folder(item, [...path, if (name.isEmpty) '-' else name], auth, variables, directory);
      } else if (item['request'] case final request?) {
        try {
          final r = _request(name, item, request, auth, directory);
          group.requests.add(HttpFile.parse('').add(r));
        } on NotStorable {
          miss(LeftOut.request, name);
        }
      }
    }
    if (group.requests.isEmpty && (path.length > 1 || groups.length > 1)) groups.remove(group);
  }

  Saved _request(String name, Map<String, dynamic> item, Object request, Map<String, dynamic>? auth, String directory) {
    final r = request is Map<String, dynamic> ? request : {'url': _text(request)};
    var url = _url(r['url']);
    var headers = switch (r['header']) {
      final String s => headerPairs(_known(s)),
      final list => [
        for (final h in _maps(list).where(_on))
          if (_text(h['key']).trim().isNotEmpty) Pair(_oneLine(_text(h['key'])), _known(_oneLine(_text(h['value'])))),
      ],
    };
    final method = _text(r['method']).trim().toUpperCase(), graph = method == 'POST' ? _graphql(r['body']) : null;
    final (type, body, files) = graph == null ? _body(name, r['body'], directory) : ('', graph, false);
    // Several parts only make sense with their boundary.
    final behavior = item['protocolProfileBehavior'];
    final untyped = behavior is Map && behavior['disabledSystemHeaders'] is Map
        ? behavior['disabledSystemHeaders']['content-type'] == true
        : false;
    if (isMultipart(type) || type.isNotEmpty && !untyped && headerOf(headers, 'Content-Type').isEmpty) {
      headers = setHeader(headers, 'Content-Type', type);
    }
    if (r['auth'] case final Map<String, dynamic> own) auth = own;
    if (auth != null) (url, headers) = _auth(name, auth, url, headers);
    final (takes, more) = _script(item);
    if (more) miss(LeftOut.script, name);
    return Saved(
      // The address is shown anyway if there is none.
      name: name == _known(_text(r['url'] is Map ? r['url']['raw'] : r['url'])).trim() ? '' : name,
      method: graph != null
          ? graphqlMethod
          : method.isEmpty
          ? 'GET'
          : method,
      url: url,
      headers: headerLines(headers),
      body: body,
      files: files,
      http1: behavior is Map && behavior['protocolVersion'] == 'http1',
      takes: takes,
    );
  }

  static String _oneLine(String s) => s.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();

  /// Postman encodes when it sends. Variables stay as they are.
  static String _encode(String s) => s.splitMapJoin(
    _use,
    onMatch: (m) => m[0]!,
    onNonMatch: (s) =>
        s.replaceAllMapped(RegExp(r'[\s"<>`]|[^\x00-\x7f]+', unicode: true), (m) => Uri.encodeComponent(m[0]!)),
  );

  String _url(Object? v) {
    var url = '';
    if (v is Map<String, dynamic>) {
      String joined(Object? parts, String by) =>
          parts is List ? parts.map((p) => p is Map ? _text(p['value']) : _text(p)).join(by) : _text(parts);
      url = _text(v['raw']).trim();
      if (url.isEmpty) {
        final scheme = _text(v['protocol']), host = joined(v['host'], '.'), port = _text(v['port']);
        final path = joined(v['path'], '/').replaceFirst(RegExp('^/'), '');
        url =
            '${scheme.isEmpty ? '' : '$scheme://'}$host${port.isEmpty ? '' : ':$port'}${path.isEmpty ? '' : '/$path'}';
      }
      final query = _maps(v['query']);
      if (query.isNotEmpty && (!query.every(_on) || queryOf(url).isEmpty)) {
        url = withQuery(
          url,
          [
            for (final q in query.where(_on)) '${_text(q['key'])}${q['value'] == null ? '' : '=${_text(q['value'])}'}',
          ].join('&'),
        );
      }
      final at = url.indexOf(RegExp('[?#]')), end = at < 0 ? url.length : at;
      var path = url.substring(0, end);
      for (final p in _maps(v['variable'])) {
        final key = _text(p['key'] ?? p['id']), value = _text(p['value']);
        if (key.isEmpty) continue;
        path = path.replaceAll(
          RegExp('(?<=/):${RegExp.escape(key)}(?=/|\$)'),
          value.isEmpty ? '{{${Imported.variableName(key)}}}' : value,
        );
      }
      url = path + url.substring(end);
    } else {
      url = _text(v).trim();
    }
    url = _encode(_known(url));
    if (url.isEmpty || RegExp(r'^[A-Za-z][\w+.-]*://').hasMatch(url)) return url;
    // It may be in the variable that comes first.
    final first = _use.matchAsPrefix(url)?[1];
    if (first != null && (variables[first]?.contains(RegExp(r'://|\{\{')) ?? true)) return url;
    return 'http://$url';
  }

  /// A query with its variables as a file has them, or null if there is none or
  /// a file cannot have it.
  String? _graphql(Object? body) {
    if (body is! Map<String, dynamic> || !_on(body) || body['mode'] != 'graphql') return null;
    final g = body['graphql'];
    if (g is! Map) return null;
    final query = _known(_text(g['query'])), variables = _known(_text(g['variables']));
    if (query.trim().isEmpty || misreadGraphQL(query, variables)) return null;
    final text = joinGraphQL(query, variables);
    try {
      HttpFile.parse('').add(Saved(name: '', method: graphqlMethod, url: 'http://a/', body: text));
      return text;
    } on NotStorable {
      return null;
    }
  }

  /// The content type, the body, and whether lines of it stand for files.
  (String, String, bool) _body(String name, Object? body, String directory) {
    const nothing = ('', '', false);
    if (body is! Map<String, dynamic> || !_on(body)) return nothing;
    String file(Object? src) {
      final path = _text(src is List ? src.firstOrNull : src).trim();
      if (src is List && src.length > 1 || path.isEmpty || !isAbsolutePath(path)) miss(LeftOut.file, name);
      return path.isEmpty || isAbsolutePath(path) || directory.isEmpty
          ? path
          : '$directory${Platform.pathSeparator}$path';
    }

    switch (body['mode']) {
      case 'raw':
        final text = _known(_text(body['raw'])).replaceAll('\r\n', '\n');
        if (text.isEmpty) return nothing;
        final language = switch (body['options']) {
          {'raw': {'language': final String l}} => l,
          _ => 'text',
        };
        final type = switch (language) {
          'json' => 'application/json',
          'xml' => 'application/xml',
          'html' => 'text/html',
          'javascript' => 'application/javascript',
          _ => 'text/plain',
        };
        return (type, text, false);
      case 'urlencoded':
        final pairs = [
          for (final p in _maps(body['urlencoded']).where(_on))
            Pair(_known(_text(p['key'])), _known(_text(p['value']))),
        ];
        return ('application/x-www-form-urlencoded', encodePairs(pairs), false);
      case 'formdata':
        final pairs = <Pair>[];
        for (final p in _maps(body['formdata']).where(_on)) {
          final key = _known(_text(p['key'])), type = _oneLine(_text(p['contentType']));
          if (p['type'] == 'file') {
            final all = p['src'] is List && (p['src'] as List).length > 1 ? p['src'] as List : [p['src']];
            for (final one in all) {
              final pair = Pair(key, file(one is List ? one.firstOrNull : one), file: true);
              pairs.add(type.isEmpty ? pair : Pair.part(key, pair.value, partText(pair, type: type), file: true));
            }
          } else {
            final pair = Pair(key, _known(_text(p['value'])));
            pairs.add(type.isEmpty ? pair : Pair.part(pair.name, pair.value, partText(pair, type: type), file: false));
          }
        }
        if (misread(pairs)) throw NotStorable();
        final boundary = newBoundary(), text = multipartText(pairs, boundary);
        return text.isEmpty ? nothing : ('multipart/form-data; boundary=$boundary', text, true);
      case 'file':
        final path = file(body['file'] is Map ? (body['file'] as Map)['src'] : body['src']);
        return path.isEmpty ? nothing : (typeOfFile(path), bodyOfFile(path), true);
      case 'graphql':
        final g = body['graphql'];
        if (g is! Map) return nothing;
        final variables = g['variables'], text = _known(_text(variables)).trim();
        return (
          'application/json',
          '{\n  "query": ${_known(jsonEncode(_text(g['query'])))}${text.isEmpty ? '' : ',\n  "variables": $text'}\n}',
          false,
        );
    }
    return nothing;
  }

  (String, List<Pair>) _auth(String name, Map<String, dynamic> auth, String url, List<Pair> headers) {
    final type = _text(auth['type']), given = auth[type];
    final fields = given is Map<String, dynamic> ? given : {for (final f in _maps(given)) _text(f['key']): f['value']};
    String field(String key) => _known(_oneLine(_text(fields[key])));
    (String, List<Pair>) header(String value) =>
        (url, headerOf(headers, 'Authorization').isEmpty ? [...headers, Pair('Authorization', value)] : headers);
    switch (type) {
      case '' || 'noauth':
        return (url, headers);
      case 'bearer':
        return header('Bearer ${field('token')}');
      case 'basic':
        return header(basicAuth(field('username'), field('password')));
      case 'apikey' when field('key').isNotEmpty:
        final pair = Pair(field('key'), field('value'));
        if (field('in') != 'query') return (url, [...headers, pair]);
        final query = queryOf(url);
        return (withQuery(url, '$query${query.isEmpty ? '' : '&'}${pair.encoded}'), headers);
      case 'oauth2' when field('accessToken').isNotEmpty:
        final prefix = field('headerPrefix');
        return header('${prefix.isEmpty ? 'Bearer' : prefix} ${field('accessToken')}');
    }
    miss(LeftOut.auth, name);
    return (url, headers);
  }

  static final _json = RegExp(
    r'(?:var|let|const)\s+(\w+)\s*=\s*(?:pm\.response\.json\(\)|JSON\.parse\(\s*responseBody\s*\))\s*;?',
  );
  static final _set = RegExp(
    r'''(?:pm\.(?:environment|globals|collectionVariables|variables)\.set|postman\.set(?:Environment|Global)Variable)\(\s*("(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')\s*,\s*(pm\.response\.json\(\)|\w+)((?:\.[A-Za-z_$][\w$]*|\[\s*(?:\d+|"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*')\s*\])*)\s*\)\s*;?''',
  );

  /// The values that a script takes from the answer, and whether it does more.
  (List<Take>, bool) _script(Map<String, dynamic> item) {
    final takes = <Take>[];
    var more = false;
    for (final e in _maps(item['event'])) {
      final script = e['script'], exec = script is Map ? script['exec'] : null;
      if (!_on(e)) continue;
      var text = exec is List ? exec.map(_text).join('\n') : _text(exec);
      if (e['listen'] == 'test' && item['request'] != null) {
        final names = {for (final m in _json.allMatches(text)) m[1]!};
        text = text.replaceAllMapped(_set, (m) {
          // The same as in a .http file, but for the names.
          final take = takesIn('client.global.set(${Imported.variableName(m[1]!)}, response.body${m[3]})').firstOrNull;
          if (take == null || !m[2]!.startsWith('pm.') && !names.contains(m[2])) return m[0]!;
          takes.add(take.$1);
          return '';
        });
        if (takes.isNotEmpty) text = text.replaceAll(_json, '');
      }
      // Without comments, which do nothing.
      if (text.replaceAll(RegExp(r'^\s*//.*$', multiLine: true), '').trim().isNotEmpty) more = true;
    }
    return (takes, more);
  }
}
