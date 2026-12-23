import 'dart:convert';
import 'dart:io';

/// One field of a message.
class ProtoField {
  ProtoField(this.name, this.number, this.type, {this.repeated = false, this.key});

  final String name;
  final int number;

  /// A type of the language such as "int32", or the full name of a message or
  /// an enum. Of a map, that of its values.
  String type;
  final bool repeated;

  /// The type of the keys if this is a map.
  final String? key;
}

/// What .proto files define. It has plain values only, so that it can go to
/// another isolate.
class ProtoSchema {
  ProtoSchema();

  /// Reads the text of files by their names. What a file defines is known to
  /// all others, whatever they import.
  factory ProtoSchema.parse(Map<String, String> files) {
    final schema = ProtoSchema();
    _Parser(_wellKnown, schema).file();
    for (final MapEntry(key: name, value: text) in files.entries) {
      final part = ProtoSchema(), parser = _Parser(text, part);
      try {
        parser.file();
      } on FormatException {
        schema.problems.add('$name:${parser.line}');
        continue;
      }
      schema.files++;
      part.messages.forEach((k, v) => schema.messages.putIfAbsent(k, () => v));
      part.enums.forEach((k, v) => schema.enums.putIfAbsent(k, () => v));
      part.methods.forEach((k, v) => schema.methods.putIfAbsent(k, () => v));
    }
    schema._resolve();
    return schema;
  }

  /// Reads files, and all .proto files in folders and those inside them.
  factory ProtoSchema.load(List<String> paths) {
    final files = <String, String>{}, missing = <String>[];
    final walked = <String>{};
    var seen = 0;
    void read(File f) {
      try {
        if (f.lengthSync() > 5000000) return; // not written by anyone
        files[f.path] = utf8.decode(f.readAsBytesSync(), allowMalformed: true);
      } on FileSystemException {
        missing.add(f.path);
      }
    }

    void walk(Directory d, {bool chosen = false}) {
      final List<FileSystemEntity> inside;
      try {
        if (!walked.add(d.resolveSymbolicLinksSync())) return; // links may go round in circles
        inside = d.listSync(followLinks: false)..sort((a, b) => a.path.compareTo(b.path));
      } on FileSystemException {
        if (chosen) missing.add(d.path);
        return;
      }
      for (final e in inside) {
        // Someone may choose a whole disk by mistake.
        if (++seen > 200000 || files.length >= 5000) return;
        final name = e.uri.pathSegments.lastWhere((s) => s.isNotEmpty);
        if (name.startsWith('.') || name == 'node_modules') continue;
        if (e is Directory || e is Link && FileSystemEntity.isDirectorySync(e.path)) {
          walk(Directory(e.path));
        } else if (name.endsWith('.proto') && FileSystemEntity.isFileSync(e.path)) {
          read(File(e.path));
        }
      }
    }

    for (final path in paths) {
      if (FileSystemEntity.isDirectorySync(path)) {
        walk(Directory(path), chosen: true);
      } else {
        read(File(path));
      }
    }
    return ProtoSchema.parse(files)..problems.insertAll(0, missing);
  }

  static const scalars = {
    'double', 'float', 'int32', 'int64', 'uint32', 'uint64', 'sint32', 'sint64', //
    'fixed32', 'fixed64', 'sfixed32', 'sfixed64', 'bool', 'string', 'bytes',
  };

  /// By full name, and in it by number.
  final messages = <String, Map<int, ProtoField>>{};
  final enums = <String, Map<int, String>>{};

  /// What goes in and out, by "package.Service/Method".
  final methods = <String, (String, String)>{};

  /// How many files were read, and where others stopped making sense.
  int files = 0;
  final problems = <String>[];

  bool get isEmpty => files == 0;

  /// The messages of the user's files.
  Iterable<String> get own => messages.keys.where((n) => !n.startsWith('google.protobuf.'));

  /// The type of a body, if its content type or the address tells. gRPC and
  /// Connect call "/package.Service/Method", maybe below a path of a proxy.
  String? typeOf(String url, String contentType, {required bool response}) {
    final named = RegExp(r';\s*(?:messagetype|proto)="?([\w.]+)', caseSensitive: false).firstMatch(contentType)?[1];
    if (named != null && messages.containsKey(named)) return named;
    final parts = Uri.tryParse(url)?.pathSegments ?? const [];
    if (parts.length < 2) return null;
    final method = methods['${parts[parts.length - 2]}/${parts.last}'];
    final type = response ? method?.$2 : method?.$1;
    return messages.containsKey(type) ? type : null;
  }

  void _resolve() {
    /// Looks from the inside out, as the language says.
    String find(String type, String scope) {
      if (type.startsWith('.')) return type.substring(1);
      if (scalars.contains(type)) return type;
      for (var at = scope; ; at = at.contains('.') ? at.substring(0, at.lastIndexOf('.')) : '') {
        final full = at.isEmpty ? type : '$at.$type';
        if (messages.containsKey(full) || enums.containsKey(full)) return full;
        if (at.isEmpty) return type;
      }
    }

    messages.forEach((name, fields) {
      for (final f in fields.values) {
        f.type = find(f.type, name);
      }
    });
    methods.updateAll((name, m) {
      final service = name.substring(0, name.indexOf('/'));
      return (find(m.$1, service), find(m.$2, service));
    });
  }
}

/// Those that come with every compiler, so nobody has them among their files.
const _wellKnown = '''
package google.protobuf;
message Any { string type_url = 1; bytes value = 2; }
message Timestamp { int64 seconds = 1; int32 nanos = 2; }
message Duration { int64 seconds = 1; int32 nanos = 2; }
message Empty {}
message FieldMask { repeated string paths = 1; }
message Struct { map<string, Value> fields = 1; }
message Value {
  NullValue null_value = 1; double number_value = 2; string string_value = 3; bool bool_value = 4;
  Struct struct_value = 5; ListValue list_value = 6;
}
enum NullValue { NULL_VALUE = 0; }
message ListValue { repeated Value values = 1; }
message DoubleValue { double value = 1; }
message FloatValue { float value = 1; }
message Int64Value { int64 value = 1; }
message UInt64Value { uint64 value = 1; }
message Int32Value { int32 value = 1; }
message UInt32Value { uint32 value = 1; }
message BoolValue { bool value = 1; }
message StringValue { string value = 1; }
message BytesValue { bytes value = 1; }
''';

/// Reads as much of the language as decoding needs, and skips the rest.
class _Parser {
  _Parser(this.text, this.out) {
    _next();
  }

  static final _space = RegExp(r'(?:\s+|//[^\n]*|/\*[^]*?\*/)*');
  static final _token = RegExp(
    r'''\.?[A-Za-z_][\w.]*|\d[\w.+-]*|\.\d[\w+-]*|"(?:[^"\\\n]|\\.)*"|'(?:[^'\\\n]|\\.)*'|[^\s\w]''',
  );

  final String text;
  final ProtoSchema out;
  int _at = 0, _start = 0;

  /// The token to read next, or empty at the end.
  String token = '';

  int get line => '\n'.allMatches(text.substring(0, _start)).length + 1;

  void _next() {
    _start = _space.matchAsPrefix(text, _at)!.end;
    final m = _token.matchAsPrefix(text, _start);
    token = m?[0] ?? '';
    _at = m?.end ?? _start;
  }

  String take() {
    if (token.isEmpty) throw const FormatException('unexpected end');
    final t = token;
    _next();
    return t;
  }

  bool accept(String t) {
    if (token != t) return false;
    _next();
    return true;
  }

  void expect(String t) {
    if (!accept(t)) throw FormatException('expected $t');
  }

  String name() {
    if (!RegExp(r'^\.?[A-Za-z_]').hasMatch(token)) throw const FormatException('expected a name');
    return take();
  }

  int number() {
    final minus = accept('-'), t = token;
    final n = t.length > 1 && t.startsWith('0') && !t.toLowerCase().startsWith('0x')
        ? int.tryParse(t, radix: 8)
        : int.tryParse(t);
    if (n == null) throw const FormatException('expected a number');
    take();
    return minus ? -n : n;
  }

  /// Skips a statement, up to its semicolon or the end of its block.
  void skip() {
    for (var depth = 0; ;) {
      final t = take();
      if (t == '{' || t == '[') depth++;
      if (t == ']') depth--;
      if (t == '}' && --depth == 0) {
        accept(';');
        return;
      }
      if (t == ';' && depth == 0) return;
    }
  }

  /// Skips "[deprecated = true]".
  void options() {
    if (token != '[') return;
    var depth = 0;
    do {
      final t = take();
      if (t == '[') depth++;
      if (t == ']') depth--;
    } while (depth > 0);
  }

  void file() {
    var package = '';
    while (token.isNotEmpty) {
      switch (token) {
        case ';' || 'export' || 'local': // the last two stand before a message or an enum
          take();
        case 'package':
          take();
          package = name();
          expect(';');
        case 'message':
          take();
          message(package);
        case 'enum':
          take();
          enumeration(package);
        case 'service':
          take();
          service(package);
        case 'syntax' || 'edition' || 'import' || 'option' || 'extend':
          skip();
        default:
          throw const FormatException('unknown statement');
      }
    }
  }

  static String _join(String scope, String name) => scope.isEmpty ? name : '$scope.$name';

  void message(String scope) => fieldsOf(_join(scope, name()));

  void fieldsOf(String full) {
    final fields = out.messages[full] = {};
    expect('{');
    while (!accept('}')) {
      statement(full, fields);
    }
  }

  void statement(String full, Map<int, ProtoField> fields) {
    switch (token) {
      case ';':
        take();
        return;
      case 'message':
        take();
        message(full);
        return;
      case 'enum':
        take();
        enumeration(full);
        return;
      case 'option' || 'reserved' || 'extensions' || 'extend':
        skip();
        return;
      case 'oneof':
        take();
        name();
        expect('{');
        while (!accept('}')) {
          statement(full, fields);
        }
        return;
    }
    final repeated = accept('repeated');
    if (!repeated && !accept('optional')) accept('required');
    var type = name();
    String? key;
    if (type == 'map' && accept('<')) {
      key = name();
      expect(',');
      type = name();
      expect('>');
    }
    var called = name();
    expect('=');
    final n = number();
    options();
    if (type == 'group' && token == '{') {
      type = '.$full.$called';
      fieldsOf('$full.$called');
      called = called.toLowerCase();
    } else {
      expect(';');
    }
    fields[n] = ProtoField(called, n, type, repeated: repeated, key: key);
  }

  void enumeration(String scope) {
    final values = out.enums[_join(scope, name())] = {};
    expect('{');
    while (!accept('}')) {
      if (accept(';')) continue;
      if (token == 'option' || token == 'reserved') {
        skip();
        continue;
      }
      final called = name();
      expect('=');
      values.putIfAbsent(number(), () => called); // others are aliases
      options();
      expect(';');
    }
  }

  void service(String scope) {
    final full = _join(scope, name());
    expect('{');
    while (!accept('}')) {
      if (accept(';')) continue;
      if (token != 'rpc') {
        skip();
        continue;
      }
      take();
      final method = name();
      String type() {
        expect('(');
        var t = name();
        if (t == 'stream' && token != ')') t = name();
        expect(')');
        return t;
      }

      final input = type();
      expect('returns');
      out.methods['$full/$method'] = (input, type());
      if (token == '{') {
        skip();
      } else {
        expect(';');
      }
    }
  }
}
