import 'dart:convert';

import 'package:yaml/yaml.dart';

import 'environments.dart';
import 'http_file.dart';
import 'imported.dart';
import 'request_parts.dart';
import 'upload.dart';

typedef _Map = Map<String, dynamic>;

/// The requests that an OpenAPI document describes, versions 3 and 2, with
/// the examples in it or values that fit. Each tag becomes a group.
class OpenApi extends Imported {
  OpenApi._(super.name, this._doc);

  final _Map _doc;
  late final bool _old = _doc.containsKey('swagger');

  /// Returns null if the text is no such document.
  static OpenApi? parse(String text) {
    Object? doc;
    try {
      if (text.startsWith('\ufeff')) text = text.substring(1);
      doc = text.trimLeft().startsWith('{') ? jsonDecode(text) : _plain(loadYaml(text), {});
    } on FormatException {
      return null;
    }
    if (doc is! _Map) return null;
    if (!'${doc['openapi']}'.startsWith('3') && !'${doc['swagger']}'.startsWith('2')) return null;
    final title = '${_map(doc['info'])['title'] ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim();
    return OpenApi._(title.isEmpty ? 'API' : title, doc).._read();
  }

  /// What YAML holds, as JSON would. An alias stays one thing, so that a few
  /// lines cannot grow without end.
  static Object? _plain(Object? v, Map<YamlNode, Object?> known) {
    if (v is! YamlNode) return v is double && !v.isFinite ? '$v' : v;
    if (v is YamlScalar) return _plain(v.value, known);
    if (known.containsKey(v)) return known[v];
    if (v is YamlList) {
      final out = known[v] = <dynamic>[];
      out.addAll([for (final n in v.nodes) _plain(n, known)]);
      return out;
    }
    final out = known[v] = <String, dynamic>{};
    for (final MapEntry(:key, :value) in (v as YamlMap).nodes.entries) {
      final name = '${(key as YamlNode).value}', plain = _plain(value, known);
      if (name == '<<') {
        for (final m in plain is List ? plain : [plain]) {
          if (m is _Map) m.forEach((k, v) => out.putIfAbsent(k, () => v));
        }
      } else {
        out[name] = plain;
      }
    }
    return out;
  }

  static _Map _map(Object? v) => v is _Map ? v : const {};
  static List<Object?> _list(Object? v) => v is List ? v : const [];

  /// What a reference stands for.
  _Map _at(Object? v) {
    for (var i = 0; i < 20 && v is _Map && v[r'$ref'] is String; i++) {
      final ref = v[r'$ref'] as String;
      if (!ref.startsWith('#')) {
        miss(LeftOut.reference, ref);
        return const {};
      }
      Object? now = _doc;
      for (var step in ref.substring(1).split('/').skip(1)) {
        try {
          step = Uri.decodeComponent(step);
        } on ArgumentError {
          // Then it is meant as it is.
        }
        step = step.replaceAll('~1', '/').replaceAll('~0', '~');
        now = now is _Map ? now[step] : (now is List ? now.elementAtOrNull(int.tryParse(step) ?? -1) : null);
      }
      v = now;
    }
    return _map(v);
  }

  /// The variable for the server.
  String _base = 'baseUrl';

  static const _methods = ['get', 'post', 'put', 'patch', 'delete', 'head', 'options', 'trace'];

  void _read() {
    final base = _server(_doc) ?? '';
    // One without a host is relative to where the document was.
    if (base.contains('://')) {
      variables['baseUrl'] = base;
    } else {
      // By a name of its own, or it would go to the server of something else.
      _base = '${Imported.variableName(name.replaceAll(RegExp(r'[{}$]'), ''))}_baseUrl';
      miss(LeftOut.variable, _base);
    }
    final byTag = <String, ImportedGroup>{};
    // In the order that the document gives.
    for (final tag in _list(_doc['tags'])) {
      final tagName = '${_map(tag)['name'] ?? ''}'.trim();
      if (tagName.isNotEmpty) byTag[tagName] = ImportedGroup([name, tagName], const {});
    }
    for (final MapEntry(key: path, value: item) in _map(_doc['paths']).entries) {
      if (!path.startsWith('/')) continue; // an extension
      final all = _at(item);
      for (final method in _methods) {
        if (all[method] case final _Map op) {
          final title = [
            op['summary'],
            op['operationId'],
            '${method.toUpperCase()} $path',
          ].map((s) => '${s ?? ''}'.replaceAll(RegExp(r'\s+'), ' ').trim()).firstWhere((s) => s.isNotEmpty);
          final tag = '${_list(op['tags']).firstOrNull ?? ''}'.trim();
          final group = byTag[tag] ??= ImportedGroup([name, if (tag.isNotEmpty) tag], const {});
          try {
            group.requests.add(HttpFile.parse('').add(_request(title, method, path, all, op)));
          } on NotStorable {
            miss(LeftOut.request, title);
          }
        }
      }
    }
    groups.addAll(byTag.values.where((g) => g.requests.isNotEmpty));
    if (groups.isEmpty) groups.add(ImportedGroup([name], const {}));
  }

  /// The first address in [at], or null if it has none.
  String? _server(_Map at) {
    if (_old) {
      final host = '${at['host'] ?? ''}', schemes = [for (final s in _list(at['schemes'])) '$s'];
      final path = '${at['basePath'] ?? ''}'.replaceFirst(RegExp(r'/+$'), '');
      final scheme = schemes.isEmpty || schemes.contains('https') ? 'https' : schemes.first;
      return host.isEmpty ? path : '$scheme://$host$path';
    }
    final server = _map(_list(at['servers']).firstOrNull);
    if (server['url'] == null) return null;
    final values = _map(server['variables']);
    final url = '${server['url']}'.replaceAllMapped(_inBraces, (m) {
      final value = _map(values[m[1]])['default'];
      return value == null ? _use(m[1]!) : '$value';
    });
    return url.trim().replaceFirst(RegExp(r'/+$'), '');
  }

  static final _inBraces = RegExp(r'\{([^{}]+)\}');
  static String _use(String name) => '{{${Imported.variableName(name)}}}';

  Saved _request(String title, String method, String path, _Map item, _Map op) {
    // Those of the operation come before those of the path.
    final parameters = <(String, String), _Map>{};
    for (final p in [..._list(item['parameters']), ..._list(op['parameters'])].map(_at)) {
      if (p['name'] != null) parameters[('${p['in']}', '${p['name']}')] = p;
    }
    final query = <Pair>[], headers = <Pair>[], cookies = <String>[], form = <_Map>[];
    _Map? body;
    for (final MapEntry(key: (place, name), value: p) in parameters.entries) {
      final needed = p['required'] == true;
      switch (place) {
        case 'path':
          final value = _value(p, name);
          path = path.replaceAll('{$name}', value.startsWith('{{') ? value : Uri.encodeComponent(value));
        case 'query' when needed:
          query.add(Pair(name, _value(p, name)));
        case 'header' when needed && !const {'accept', 'content-type', 'authorization'}.contains(name.toLowerCase()):
          headers.add(Pair(name, _oneLine(_value(p, name))));
        case 'cookie' when needed:
          cookies.add('$name=${_oneLine(_value(p, name))}');
        case 'formData':
          form.add(p);
        case 'body':
          body = p;
      }
    }
    path = path.replaceAllMapped(_inBraces, (m) {
      final already = m.start > 0 && m.input[m.start - 1] == '{';
      return already ? m[0]! : _use(m[1]!);
    });

    _security(title, op.containsKey('security') ? op['security'] : _doc['security'], query, headers, cookies);
    if (cookies.isNotEmpty) headers.add(Pair('Cookie', cookies.join('; ')));

    var (type, text, files) = ('', '', false);
    if (_old) {
      final consumes = _list(op['consumes'] ?? _doc['consumes']).map((c) => '$c').toList();
      if (form.isNotEmpty) {
        final many = form.any((p) => p['type'] == 'file') || consumes.firstOrNull == 'multipart/form-data';
        (type, text, files) = _form(title, many, {for (final p in form) '${p['name']}': p});
      } else if (body != null) {
        (type, text, files) = _content(title, {
          for (final c in consumes.isEmpty ? const ['application/json'] : consumes) c: body,
        });
      }
    } else if (op['requestBody'] != null) {
      (type, text, files) = _content(title, _map(_at(op['requestBody'])['content']));
    }
    if (type.isNotEmpty) headers.add(Pair('Content-Type', type));

    final own = _old ? null : _server(op) ?? _server(item);
    final at = own == null || !own.contains('://') ? _use(_base) : own;
    return Saved(
      name: title,
      method: method.toUpperCase(),
      url: withQuery('$at${path.replaceAll(RegExp(r'\s'), '%20')}', encodePairs(query)),
      headers: headerLines(headers),
      body: text,
      files: files,
    );
  }

  static String _oneLine(String s) => s.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();

  static String _flat(Object? v) => v is Map || v is List ? jsonEncode(v) : '$v';

  /// The value of a parameter, or a variable to be asked for.
  String _value(_Map p, String name) {
    final schema = p.containsKey('schema') ? _at(p['schema']) : p;
    final given = _example(p) ?? _example(schema) ?? schema['default'] ?? _list(schema['enum']).firstOrNull;
    if (given != null) return given is List ? given.map(_flat).join(',') : _flat(given);
    return _use(name);
  }

  /// An example as it is written: a value, or the first of several.
  Object? _example(_Map at) {
    if (at['example'] != null) return at['example'];
    return switch (at['examples']) {
      final List<dynamic> l => l.firstOrNull,
      final _Map m when m.isNotEmpty => _at(m.values.first)['value'],
      _ => at['x-example'],
    };
  }

  void _security(String title, Object? security, List<Pair> query, List<Pair> headers, List<String> cookies) {
    // Any of them is enough; an empty one means that none is needed.
    final needed = _list(security).map(_map).where((s) => s.isNotEmpty).firstOrNull;
    final schemes = _map(_old ? _doc['securityDefinitions'] : _map(_doc['components'])['securitySchemes']);
    for (final id in needed?.keys ?? const <String>[]) {
      final s = _at(schemes[id]), name = '${s['name'] ?? ''}';
      switch (('${s['type']}', '${s['scheme'] ?? ''}'.toLowerCase())) {
        case ('basic', _) || ('http', 'basic'):
          headers.add(Pair('Authorization', basicAuth('{{username}}', '{{password}}')));
        case ('http', 'bearer') || ('oauth2', _) || ('openIdConnect', _):
          headers.add(const Pair('Authorization', 'Bearer {{token}}'));
        case ('apiKey', _) when Environments.isVariable(Imported.variableName(name)):
          switch (s['in']) {
            case 'query':
              query.add(Pair(name, _use(name)));
            case 'cookie':
              cookies.add('$name=${_use(name)}');
            case _:
              headers.add(Pair(name, _use(name)));
          }
        case _:
          miss(LeftOut.auth, title);
      }
    }
  }

  static bool _isJson(String type) => type.contains('json') || type == '*/*';

  /// The content type, the body, and whether lines of it stand for files.
  (String, String, bool) _content(String title, _Map content) {
    if (content.isEmpty) return const ('', '', false);
    String? first(bool Function(String) fits) => content.keys.where((k) => fits(k.toLowerCase())).firstOrNull;
    final type =
        first((k) => k.startsWith('application/json')) ??
        first(_isJson) ??
        first((k) => k.startsWith('application/x-www-form-urlencoded')) ??
        first((k) => k.startsWith('multipart/form-data')) ??
        content.keys.first;
    final media = _map(content[type]), schema = _at(media['schema']), given = _example(media);
    final name = type == '*/*' ? 'application/json' : type;
    if (type.startsWith('application/x-www-form-urlencoded') || type.startsWith('multipart/form-data')) {
      final all = _Map.of(_properties(schema));
      if (given is _Map) {
        for (final MapEntry(:key, :value) in given.entries) {
          all[key] = {'example': value};
        }
      }
      return _form(title, type.startsWith('multipart'), all);
    }
    if (_isJson(type)) {
      if (given == null && schema.isEmpty) return (name, '', false);
      _budget = 5000;
      final value = given ?? _sample(schema, 0);
      return (name, value is String && given != null ? value : _pretty.convert(value), false);
    }
    final text = given ?? _example(schema);
    if (text is String) return (name, text, false);
    if (_isFile(schema) || type.startsWith(RegExp('image/|audio/|video/|application/octet-stream'))) {
      miss(LeftOut.file, title);
    } else {
      miss(LeftOut.body, title);
    }
    return (name.contains('*') ? '' : name, '', false);
  }

  static const _pretty = JsonEncoder.withIndent('  ');

  static bool _isFile(_Map s) =>
      s['type'] == 'file' || s['format'] == 'binary' || s.containsKey('contentMediaType') && s['example'] == null;

  (String, String, bool) _form(String title, bool parts, _Map fields) {
    final pairs = <Pair>[];
    for (final MapEntry(key: name, value: field) in fields.entries) {
      final schema = _at(field), one = _at(schema['items']);
      if (schema['readOnly'] == true) continue;
      if (parts && (_isFile(schema) || _isFile(one))) {
        miss(LeftOut.file, title);
        pairs.add(Pair(name, '', file: true));
      } else {
        _budget = 5000;
        pairs.add(Pair(name, _flat(_sample(schema, 0) ?? '')));
      }
    }
    if (!parts) return ('application/x-www-form-urlencoded', encodePairs(pairs), false);
    if (misread(pairs)) throw NotStorable();
    final boundary = newBoundary();
    return ('multipart/form-data; boundary=$boundary', multipartText(pairs, boundary), true);
  }

  /// The fields of an object, with those of all that it is made of.
  _Map _properties(_Map schema, [int depth = 0]) => {
    if (depth < 8)
      for (final part in _list(schema['allOf'])) ..._properties(_at(part), depth + 1),
    ..._map(schema['properties']),
  };

  /// Counts down, since schemas may refer to each other many times.
  int _budget = 0;

  /// A value that fits a schema.
  Object? _sample(_Map schema, int depth) {
    if (_example(schema) case final given?) return given;
    if (schema['default'] != null) return schema['default'];
    if (schema.containsKey('const')) return schema['const'];
    if (_list(schema['enum']).firstOrNull case final first?) return first;
    if (--_budget < 0 || depth > 8) return null;
    for (final kind in ['oneOf', 'anyOf']) {
      final choices = _list(schema[kind]).map(_at).where((s) => s['type'] != 'null');
      if (choices.isNotEmpty && schema['properties'] == null) return _sample(choices.first, depth + 1);
    }
    final parts = _list(schema['allOf']);
    final fields = _properties(schema);
    if (fields.isNotEmpty) {
      return {
        for (final MapEntry(:key, :value) in fields.entries)
          if (_at(value) case final field when field['readOnly'] != true) key: _sample(field, depth + 1),
      };
    }
    if (parts.isNotEmpty) return _sample(_at(parts.first), depth + 1);
    final type = switch (schema['type']) {
      final List<dynamic> l => l.where((t) => t != 'null').firstOrNull,
      final t => t,
    };
    return switch (type) {
      'array' => [if (depth < 8) _sample(_at(schema['items']), depth + 1)].where((v) => v != null).toList(),
      'integer' || 'number' => schema['minimum'] is num ? schema['minimum'] : 0,
      'boolean' => false,
      'string' => switch (schema['format']) {
        'date-time' => '2026-01-01T00:00:00Z',
        'date' => '2026-01-01',
        'uuid' => '00000000-0000-0000-0000-000000000000',
        'email' => 'user@example.com',
        'uri' || 'url' => 'https://example.com/',
        _ => '',
      },
      'null' => null,
      'object' || _ when type == 'object' || schema.containsKey('additionalProperties') => <String, dynamic>{},
      _ => null,
    };
  }
}
