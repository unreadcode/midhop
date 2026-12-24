import 'dart:convert';
import 'dart:io';

import 'graphql_request.dart';
import 'http_file.dart';
import 'imported.dart';
import 'request_parts.dart';
import 'upload.dart';

/// The requests of a group as a collection that Postman reads, the way back
/// from postman.dart.
class PostmanExport {
  PostmanExport._(this._file, this._directory);

  /// [directory] is that of the file, where its relative paths start.
  factory PostmanExport.of(String name, HttpFile file, {required String directory}) {
    final out = PostmanExport._(file, directory);
    final items = [for (final (i, r) in file.requests.indexed) ?out._item(i, r)];
    final variables = [for (final MapEntry(:key, :value) in file.variables.entries) _field(key, out._known(value))];
    // Those that come from an answer are there once its request has run.
    out.needed.removeAll([
      ...file.variables.keys,
      for (final r in file.requests)
        for (final t in r.takes) t.name,
    ]);
    out._json = {
      'info': {'name': name, 'schema': schema},
      'item': items,
      if (variables.isNotEmpty) 'variable': variables,
    };
    return out;
  }

  static const schema = 'https://schema.getpostman.com/json/collection/v2.1.0/collection.json';

  final HttpFile _file;
  final String _directory;
  late final Map<String, Object?> _json;

  /// What is missing, and in which requests or by which names.
  final left = <LeftOut, Set<String>>{};

  /// Variables whose values are not in the file. Those of the environments may
  /// be secret, so they are not written.
  final needed = <String>{};

  String get text => '${const JsonEncoder.withIndent('  ').convert(_json)}\n';

  void _miss(LeftOut what, String where) => (left[what] ??= {}).add(where);

  /// Writes all of it, or leaves alone what is there.
  Future<void> save(String path) async {
    final draft = File('$path.new');
    try {
      await draft.writeAsString(text, flush: true);
      await draft.rename(path);
    } on FileSystemException {
      if (draft.existsSync()) draft.deleteSync();
      rethrow;
    }
  }

  static Map<String, Object?> _field(String key, String value) => {'key': key, 'value': value, 'type': 'string'};

  static final _use = RegExp(r'\{\{\s*([^{}]+?)\s*\}\}');
  static final _shared = RegExp(r'^\$shared\s+(\S+)$');
  static final _random = RegExp(r'^\$random[A-Z]\w*$');

  /// A text with the variables by the names that Postman has for them.
  String _known(String text) => text.replaceAllMapped(_use, (m) {
    final name = m[1]!;
    if (!name.startsWith(r'$')) {
      needed.add(name);
      return '{{$name}}';
    }
    if (_shared.firstMatch(name)?[1] case final common? when !_file.variables.containsKey(common)) {
      needed.add(common);
      return '{{$common}}';
    }
    final words = name.split(RegExp(r'\s+'));
    switch (words.first) {
      case r'$guid' || r'$uuid' || r'$random.uuid':
        return r'{{$guid}}';
      case r'$isoTimestamp':
        return r'{{$isoTimestamp}}';
      case r'$timestamp' when words.length == 1:
        return r'{{$timestamp}}';
      case r'$randomInt' when words.length != 3: // or it has a range of its own
        return r'{{$randomInt}}';
    }
    if (!_random.hasMatch(name)) _miss(LeftOut.variable, name);
    return '{{$name}}';
  });

  Map<String, Object?>? _item(int index, Saved r) {
    // Without a name, Postman shows the address as well.
    final name = r.name.isEmpty ? _known(r.url) : r.name;
    if (r.method == 'WEBSOCKET' || isSocketUrl(r.url)) {
      _miss(LeftOut.request, name);
      return null;
    }
    if (_file.scripted(index)) _miss(LeftOut.script, name);
    var headers = headerPairs(r.headers);
    final type = headerOf(headers, 'Content-Type');
    final Map<String, Object?>? body;
    final graph = r.method == graphqlMethod;
    (headers, body) = graph ? (headers, _graphql(name, r)) : _body(name, type, headers, r.body);
    final Map<String, Object?>? auth;
    (headers, auth) = _auth(headers);
    final behavior = {
      if (r.http1) 'protocolVersion': 'http1',
      // It would leave the body out.
      if (body != null && const {'GET', 'HEAD', 'COPY', 'PURGE', 'UNLOCK'}.contains(r.method))
        'disableBodyPruning': true,
      // It would add one.
      if (body != null && type.isEmpty && !graph) 'disabledSystemHeaders': {'content-type': true},
    };
    return {
      'name': name,
      if (r.takes.isNotEmpty)
        'event': [
          {
            'listen': 'test',
            'script': {
              'type': 'text/javascript',
              'exec': [
                'const json = pm.response.json();',
                for (final t in r.takes)
                  t.script
                      .replaceFirst('client.global.set(', 'pm.environment.set(')
                      .replaceFirst(', response.body', ', json'),
              ],
            },
          },
        ],
      if (behavior.isNotEmpty) 'protocolProfileBehavior': behavior,
      'request': {
        'auth': ?auth,
        'method': graph ? 'POST' : r.method,
        'header': [for (final h in headers) _field(_known(h.name), _known(h.value))],
        'body': ?body,
        'url': _url(_known(r.url)),
      },
      'response': const <Object>[],
    };
  }

  /// Postman goes by the parts, and [url] as a whole is only shown.
  static Map<String, Object?> _url(String url) {
    // What is within the name of a variable separates nothing.
    final plain = url.replaceAllMapped(_use, (m) => '\x01' * m[0]!.length);
    List<String> split(int from, int to, String by) {
      final out = <String>[];
      for (var at = from; ; at++) {
        if (at < to && plain[at] != by) continue;
        out.add(url.substring(from, at));
        if (at >= to) return out;
        from = at + 1;
      }
    }

    var end = plain.length;
    final hash = plain.indexOf('#');
    if (hash >= 0) end = hash;
    final question = plain.substring(0, end).indexOf('?'), pathEnd = question < 0 ? end : question;
    final scheme = RegExp(r'^([\w+.\x01-]+)://').firstMatch(plain.substring(0, pathEnd));
    final start = scheme?.end ?? 0, slash = plain.substring(0, pathEnd).indexOf('/', start);
    final hostEnd = slash < 0 ? pathEnd : slash;
    final port = RegExp(r':(\d+|\x01+)$').firstMatch(plain.substring(start, hostEnd));
    final path = slash < 0 ? const <String>[] : split(slash + 1, pathEnd, '/');
    return {
      'raw': url,
      if (scheme != null) 'protocol': url.substring(0, scheme[1]!.length),
      'host': split(start, port == null ? hostEnd : start + port.start, '.'),
      if (port != null) 'port': url.substring(start + port.start + 1, hostEnd),
      if (slash >= 0) 'path': path,
      if (question >= 0 && question + 1 < end)
        'query': [
          for (final part in split(question + 1, end, '&'))
            if (part.indexOf('=') case final at)
              {'key': at < 0 ? part : part.substring(0, at), 'value': at < 0 ? null : part.substring(at + 1)},
        ],
      if (hash >= 0) 'hash': url.substring(hash + 1),
      // It would take these for names to fill in.
      if (path.any((p) => p.startsWith(':') && p.length > 1))
        'variable': [
          for (final p in path.toSet())
            if (p.startsWith(':') && p.length > 1) {'key': p.substring(1), 'value': p},
        ],
    };
  }

  (List<Pair>, Map<String, Object?>?) _auth(List<Pair> headers) {
    final all = [
      for (final h in headers)
        if (h.name.toLowerCase() == 'authorization') h,
    ];
    if (all.length != 1) return (headers, null);
    final (kind, first, second) = authOf(all.single.value);
    final fields = switch (kind) {
      AuthKind.bearer when first.isNotEmpty => {'token': first},
      // What is encoded is meant literally.
      AuthKind.basic when all.single.value.contains('{{') || !'$first$second'.contains('{{') => {
        'username': first,
        'password': second,
      },
      _ => null,
    };
    if (fields == null) return (headers, null);
    return (
      [
        for (final h in headers)
          if (h != all.single) h,
      ],
      {
        'type': kind.name,
        kind.name: [for (final MapEntry(:key, :value) in fields.entries) _field(key, _known(value))],
      },
    );
  }

  /// The whole path of a file. Postman puts no variables into one.
  String _path(String name, String path) {
    if (path.contains('{{')) {
      _miss(LeftOut.file, name);
      return path;
    }
    if (path.isEmpty || isAbsolutePath(path)) return path;
    _miss(LeftOut.file, name);
    return Uri.directory(_directory).resolveUri(Uri.file(path)).toFilePath();
  }

  /// Whether a text is only the line for a file with variables in it.
  static bool _filled(String text) => filesIn('', text).isNotEmpty && fileOfBody(text) == null;

  /// The body, and the headers without what Postman adds for it.
  Map<String, Object?>? _graphql(String name, Saved r) {
    final (query, variables) = splitGraphQL(r.body);
    if (query.isEmpty && variables.isEmpty) return null;
    if (r.files && filesIn('', query).isNotEmpty) {
      _miss(LeftOut.body, name);
      return null;
    }
    return {
      'mode': 'graphql',
      'graphql': {'query': _known(query), 'variables': _known(variables)},
    };
  }

  (List<Pair>, Map<String, Object?>?) _body(String name, String type, List<Pair> headers, String body) {
    if (body.isEmpty) return (headers, null);
    final kind = type.split(';').first.trim().toLowerCase();
    if (isMultipart(type)) {
      final rows = kind == 'multipart/form-data' ? multipartPairs(body) : null;
      if (rows != null) {
        return (
          // Only Postman knows its boundary.
          setHeader(headers, 'Content-Type', null),
          {
            'mode': 'formdata',
            'formdata': [for (final p in rows) ?_part(name, p)],
          },
        );
      }
      if (filesIn('Content-Type: $type', body).isNotEmpty) {
        _miss(LeftOut.body, name);
        return (headers, null);
      }
      final out = bodyToSend(headerLines(headers), body, files: false);
      return (headerPairs(out.headers), _raw(kind, textOf(out.pieces)));
    }
    if (_filled(body)) {
      _miss(LeftOut.body, name);
      return (headers, null);
    }
    if (filesIn('', body).firstOrNull case final file?) {
      return (
        headers,
        {
          'mode': 'file',
          'file': {'src': _path(name, file)},
        },
      );
    }
    if (kind == 'application/x-www-form-urlencoded' && _isForm(body)) {
      return (
        headers,
        {
          'mode': 'urlencoded',
          'urlencoded': [for (final p in pairsOf(body)) _field(_known(p.name), _known(p.value))],
        },
      );
    }
    return (headers, _raw(kind, body));
  }

  Map<String, Object?> _raw(String kind, String text) => {
    'mode': 'raw',
    'raw': _known(text),
    'options': {
      'raw': {
        'language': switch (kind) {
          _ when kind.endsWith('/json') || kind.endsWith('+json') => 'json',
          _ when kind.endsWith('/xml') || kind.endsWith('+xml') => 'xml',
          'text/html' => 'html',
          'application/javascript' || 'text/javascript' => 'javascript',
          _ => 'text',
        },
      },
    },
  };

  /// Whether rows, which Postman encodes, say the same as the text.
  static bool _isForm(String body) => body.split('&').every((part) {
    if (part.isEmpty) return true;
    if (!part.contains('=') || part.contains('\n')) return false;
    try {
      final text = Uri.decodeQueryComponent(part);
      // An encoded brace is no variable.
      return '{{'.allMatches(text).length == '{{'.allMatches(part).length;
    } on Object {
      return false; // a stray percent sign
    }
  });

  static final _name = RegExp(r'[;\s]name=("[^"]*"|[^";\s]+)', caseSensitive: false);
  static final _fileName = RegExp(r'[;\s]filename=("[^"]*"|[^";\s]+)', caseSensitive: false);

  Map<String, Object?>? _part(String name, Pair p) {
    if (_filled(p.value) && !p.file) {
      _miss(LeftOut.body, name);
      return null;
    }
    final headers = headerPairs(p.raw!.split('\n').takeWhile((l) => l.trim().isNotEmpty).join('\n'));
    final about = headerOf(headers, 'Content-Disposition'), type = headerOf(headers, 'Content-Type');
    final fileName = _fileName.firstMatch(about)?[1]?.replaceAll('"', '').replaceAll('%22', '"');
    final others = about.replaceFirst(_fileName, '').replaceFirst(_name, '').replaceAll(RegExp(r'[;\s]'), '');
    // A row has no place for more than this.
    if (fileName != (p.file ? p.value.split(RegExp(r'[/\\]')).last : null) ||
        others.toLowerCase() != 'form-data' ||
        headers.any((h) => !const {'content-disposition', 'content-type'}.contains(h.name.toLowerCase()))) {
      _miss(LeftOut.body, name);
    }
    return {
      'key': _known(p.name),
      if (p.file) 'src': _path(name, p.value) else 'value': _known(p.value),
      if (type.isNotEmpty && !(p.file && type == typeOfFile(p.value))) 'contentType': _known(type),
      'type': p.file ? 'file' : 'text',
    };
  }
}
