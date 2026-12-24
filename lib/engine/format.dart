import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'code_layout.dart';
import 'graphql.dart';
import 'json_table.dart';

String formatSize(int bytes) {
  if (bytes < 1000) return '$bytes B';
  var v = bytes / 1000;
  for (final unit in ['kB', 'MB', 'GB']) {
    if (v < 999.5 || unit == 'GB') return '${v.toStringAsFixed(v < 9.95 ? 1 : 0)} $unit';
    v /= 1000;
  }
  return '';
}

String formatTime(Duration d) {
  final ms = d.inMicroseconds / 1000;
  if (ms < 9.95) return '${ms.toStringAsFixed(1)} ms';
  if (ms < 999.5) return '${ms.round()} ms';
  final s = ms / 1000;
  if (s < 59.95) return '${s.toStringAsFixed(1)} s';
  return '${d.inMinutes} min ${d.inSeconds % 60} s';
}

/// Splits an address for display: the host, without the usual port, and the rest.
(String, String) splitUrl(String url) {
  final scheme = url.indexOf('://');
  final from = scheme < 0 ? 0 : scheme + 3;
  final end = url.indexOf(RegExp('[/?#]'), from);
  var host = end < 0 ? url.substring(from) : url.substring(from, end);
  final usual = switch (scheme < 0 ? '' : url.substring(0, scheme)) {
    'https' || 'wss' => ':443',
    'http' || 'ws' => ':80',
    _ => null,
  };
  if (usual != null && host.endsWith(usual)) host = host.substring(0, host.length - usual.length);
  return (host, end < 0 ? '' : url.substring(end));
}

/// The host, with the port unless it is the usual one.
String hostOf(String url) => splitUrl(url).$1;

String hostWithoutPort(String host) => host.replaceFirst(RegExp(r':\d+$'), '');

/// The value of Content-Type in a header block, or empty.
String contentType(String header) =>
    parseHeaders(header).where((h) => h.$1.toLowerCase() == 'content-type').firstOrNull?.$2 ?? '';

const _grpcNames = [
  'OK', 'CANCELLED', 'UNKNOWN', 'INVALID_ARGUMENT', 'DEADLINE_EXCEEDED', 'NOT_FOUND', 'ALREADY_EXISTS', //
  'PERMISSION_DENIED', 'RESOURCE_EXHAUSTED', 'FAILED_PRECONDITION', 'ABORTED', 'OUT_OF_RANGE', 'UNIMPLEMENTED',
  'INTERNAL', 'UNAVAILABLE', 'DATA_LOSS', 'UNAUTHENTICATED',
];

/// A status of gRPC with its name, such as "5 NOT_FOUND".
String grpcName(int status) => status < _grpcNames.length ? '$status ${_grpcNames[status]}' : '$status';

/// How a gRPC call ended, and what the server said about it. Null if the
/// header, which must include the trailer, does not tell.
(int, String)? grpcStatus(String header) {
  int? status;
  var message = '';
  for (final (name, value) in parseHeaders(header)) {
    switch (name.toLowerCase()) {
      case 'grpc-status':
        status = int.tryParse(value);
      case 'grpc-message':
        try {
          message = Uri.decodeComponent(value);
        } on Object {
          message = value; // a stray percent sign
        }
    }
  }
  return status == null || status < 0 ? null : (status, message);
}

/// The class of a media type, as the engine's filter names it. Empty for
/// streams and for none.
String formatOf(String type) {
  final [major, ...rest] = type.split('/');
  final minor = rest.join('/');
  if (type.isEmpty || minor == 'event-stream' || minor.startsWith('grpc')) return '';
  if (major == 'image') return 'image';
  if (major == 'audio' || major == 'video' || minor.endsWith('mpegurl') || minor == 'dash+xml') return 'media';
  if (minor == 'json' || minor.endsWith('+json')) return 'json';
  if (minor == 'html' || minor == 'xhtml+xml') return 'html';
  if (minor == 'xml' || minor.endsWith('+xml')) return 'xml';
  if (minor.endsWith('javascript') || minor.endsWith('ecmascript')) return 'js';
  if (major == 'text' || minor == 'x-www-form-urlencoded') return 'text';
  return 'binary';
}

/// The time of day, to the millisecond.
String formatClock(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.${t.millisecond.toString().padLeft(3, '0')}';
}

/// The day and the time, to the second.
String formatDate(DateTime t) {
  String two(int n) => n.toString().padLeft(2, '0');
  return '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}:${two(t.second)}';
}

String decodeText(Uint8List bytes) => utf8.decode(bytes, allowMalformed: true);

/// A name for saving what an address returned.
String fileName(String url, String type) {
  final (host, rest) = splitUrl(url);
  final path = rest.split(RegExp('[?#]')).first;
  var name = path.split('/').lastWhere((p) => p.isNotEmpty, orElse: () => host);
  name = name.replaceAll(RegExp(r'[^\w.\-]+'), '_');
  if (name.length > 80) name = name.substring(0, 80);
  if (name.contains('.') && name != host) return name;
  final media = type.split(';').first.trim().toLowerCase();
  final ending = switch (media) {
    _ when media.endsWith('json') => 'json',
    'text/html' => 'html',
    'text/css' => 'css',
    'text/plain' => 'txt',
    'image/jpeg' => 'jpg',
    'image/svg+xml' => 'svg',
    _ when media.endsWith('javascript') => 'js',
    _ when media.endsWith('xml') => 'xml',
    _ when media.startsWith('image/') => media.substring(6),
    _ => 'bin',
  };
  return '$name.$ending';
}

List<(String, String)> parseHeaders(String block) => [
  for (final line in const LineSplitter().convert(block))
    if (line.startsWith(':'))
      // An HTTP/2 pseudo field such as ":status: 200".
      if (line.indexOf(':', 1) case final i when i > 0)
        (line.substring(0, i), line.substring(i + 1).trim())
      else
        (line, '')
    else if (line.indexOf(':') case final i when i > 0 && !line.substring(0, i).contains(' '))
      (line.substring(0, i), line.substring(i + 1).trim())
    else if (line.isNotEmpty)
      ('', line),
];

/// Indents JSON without touching its values: long numbers, repeated keys and
/// escapes stay as they were sent. Returns null if [text] is not JSON, or so
/// deeply nested that the indentation would dwarf it.
String? indentJson(String text) {
  try {
    jsonDecode(text);
  } on FormatException {
    return null;
  }
  final out = StringBuffer(), most = min(40 * text.length + 1000000, 200000000);
  var depth = 0, i = 0;
  void newline() {
    out.write('\n');
    for (var n = 0; n < depth; n++) {
      out.write('  ');
    }
  }

  bool blank(int c) => c == 0x20 || c == 0x0a || c == 0x0d || c == 0x09;
  while (i < text.length) {
    if (out.length > most) return null;
    switch (text.codeUnitAt(i)) {
      case 0x22: // a string
        var end = i + 1;
        for (var c = text.codeUnitAt(end); c != 0x22; c = text.codeUnitAt(end)) {
          end += c == 0x5c ? 2 : 1;
        }
        out.write(text.substring(i, end + 1));
        i = end;
      case final c when c == 0x7b || c == 0x5b:
        var next = i + 1;
        while (blank(text.codeUnitAt(next))) {
          next++;
        }
        out.writeCharCode(c);
        final close = text.codeUnitAt(next);
        if (close == 0x7d || close == 0x5d) {
          out.writeCharCode(close);
          i = next;
        } else {
          depth++;
          newline();
        }
      case final c when c == 0x7d || c == 0x5d:
        depth--;
        newline();
        out.writeCharCode(c);
      case 0x2c:
        out.write(',');
        newline();
      case 0x3a:
        out.write(': ');
      case final c when blank(c):
        break;
      case final c:
        out.writeCharCode(c);
    }
    i++;
  }
  return out.toString();
}

/// What a piece of code is, for its colour.
enum CodePart { name, text, value, mark, word }

final _jsonToken = RegExp(r'"(?:[^"\\]|\\.)*"|-?\d[\d.eE+-]*|\b(?:true|false|null)\b');

/// Splits one line of indented JSON for colouring.
List<(CodePart, String)> jsonParts(String line) {
  final out = <(CodePart, String)>[];
  var at = 0;
  for (final m in _jsonToken.allMatches(line)) {
    if (m.start > at) out.add((CodePart.mark, line.substring(at, m.start)));
    final token = m[0]!;
    final part = !token.startsWith('"')
        ? CodePart.value
        : line.startsWith(':', m.end)
        ? CodePart.name
        : CodePart.text;
    out.add((part, token));
    at = m.end;
  }
  if (at < line.length) out.add((CodePart.mark, line.substring(at)));
  return out;
}

enum HeaderPart { method, protocol, status, name, value, mark }

final _requestLine = RegExp(r'^([A-Z]+)( )(.*)( )(HTTP/[\d.]+)$');
final _statusLine = RegExp(r'^(HTTP/[\d.]+)( )(\d{3})(.*)$');

/// Splits a line of a header block for colouring.
List<(HeaderPart, String)> headerParts(String line) {
  if (_requestLine.firstMatch(line) case final m?) {
    return [(HeaderPart.method, m[1]!), (HeaderPart.value, m[2]! + m[3]! + m[4]!), (HeaderPart.protocol, m[5]!)];
  }
  if (_statusLine.firstMatch(line) case final m?) {
    return [
      (HeaderPart.protocol, m[1]!),
      (HeaderPart.mark, m[2]!),
      (HeaderPart.status, m[3]!),
      (HeaderPart.value, m[4]!),
    ];
  }
  final colon = line.indexOf(':', 1); // the first one belongs to a pseudo field
  if (colon < 0) return [(HeaderPart.value, line)];
  final name = line.substring(0, colon), value = line.substring(colon + 1);
  return [
    (HeaderPart.name, name),
    (HeaderPart.mark, ':'),
    (
      switch (name) {
        ':method' => HeaderPart.method,
        ':status' => HeaderPart.status,
        _ => HeaderPart.value,
      },
      value,
    ),
  ];
}

/// A message as it went over the wire, but with its body decoded.
Uint8List wireBytes(String header, Uint8List body) =>
    (BytesBuilder(copy: false)
          ..add(utf8.encode(header.trim().isEmpty ? '' : '${header.trimRight()}\r\n\r\n'))
          ..add(body))
        .takeBytes();

/// Whether the bytes are something other than text.
bool looksBinary(Uint8List b) {
  final head = Uint8List.sublistView(b, 0, min(b.length, 4096));
  if (head.contains(0)) return true;
  final text = utf8.decode(head, allowMalformed: true);
  return '\uFFFD'.allMatches(text).length > 2 + text.length ~/ 20;
}

String hexLine(Uint8List b, int line) {
  final from = line * 16, to = min(from + 16, b.length);
  final hex = StringBuffer(), text = StringBuffer();
  for (var i = from; i < from + 16; i++) {
    if (i - from == 8) hex.write(' ');
    hex.write(i < to ? '${b[i].toRadixString(16).padLeft(2, '0')} ' : '   ');
    if (i < to) text.write(b[i] >= 32 && b[i] < 127 ? String.fromCharCode(b[i]) : '.');
  }
  return '${from.toRadixString(16).padLeft(8, '0')}  $hex $text';
}

/// Up to [count] bytes from [from] on, in groups of four, and what they are as
/// Latin-1 characters.
(String, String) hexGroups(Uint8List b, int from, int count) {
  final hex = StringBuffer(), text = StringBuffer();
  for (var i = from; i < min(from + count, b.length); i++) {
    if (i > from) hex.write((i - from) % 4 == 0 ? '  ' : ' ');
    hex.write(b[i].toRadixString(16).toUpperCase().padLeft(2, '0'));
    final c = b[i];
    text.writeCharCode(c >= 32 && c < 127 || c > 160 && c != 173 ? c : 0x2e);
  }
  return (hex.toString(), text.toString());
}

/// Text cut into lines short enough to lay out one at a time. It holds offsets
/// only, so that a body of many megabytes stays cheap.
class Lines {
  Lines._(this.text, this._starts, this._ends, this.folds, this.columns);

  /// [json] must come from [indentJson] or [readGraphQL]; its lines can be folded.
  /// Those between [brackets] can be, too.
  factory Lines(String text, {bool json = false, List<(int, int)> brackets = const []}) {
    const longest = 1000;
    final starts = <int>[], ends = <int>[], folds = <int, int>{}, open = <int>[];
    var columns = 0;
    for (var at = 0; at < text.length;) {
      var end = text.indexOf('\n', at);
      final next = end < 0 ? text.length : end + 1;
      if (end < 0) end = text.length;
      if (end > at && text.codeUnitAt(end - 1) == 0x0d) end--;
      final first = starts.length;
      do {
        starts.add(at);
        var stop = min(at + longest, end);
        if (stop < end && text.codeUnitAt(stop - 1) & 0xfc00 == 0xd800) stop++; // keep both halves of a character
        ends.add(stop);
        var width = stop - at;
        for (var i = at; i < stop; i++) {
          if (text.codeUnitAt(i) >= 0x1100) width++;
        }
        columns = max(columns, width);
        at = stop;
      } while (at < end);
      if (json) {
        var mark = starts[first];
        while (mark < end && text.codeUnitAt(mark) == 0x20) {
          mark++;
        }
        if (mark < end && '}]'.contains(text[mark]) && open.isNotEmpty) folds[open.removeLast()] = first;
        // A string that ends in a bracket still has its quote behind it.
        if (end > mark && '{['.contains(text[end - 1])) open.add(starts.length - 1);
      }
      at = next;
    }
    final lines = Lines._(text, Int32List.fromList(starts), Int32List.fromList(ends), folds, columns);
    for (final (from, to) in brackets) {
      final first = lines.at(from), last = lines.at(to);
      if (last > max(first, folds[first] ?? 0)) folds[first] = last;
    }
    return lines;
  }

  final String text;
  final Int32List _starts, _ends;

  /// The line of the closing bracket for each line with an opening one.
  final Map<int, int> folds;

  /// The width of the longest line in characters. Those of East Asia count as two.
  final int columns;

  int get length => _starts.length;
  String operator [](int i) => text.substring(_starts[i], _ends[i]);
  int start(int i) => _starts[i];

  /// Whether line [i] is one in the text, and not a piece of a longer one.
  bool isWhole(int i) => startsLine(i) && (i + 1 == length || startsLine(i + 1));
  bool startsLine(int i) => _starts[i] == 0 || text.codeUnitAt(_starts[i] - 1) == 0x0a;

  /// The line that holds the character at [offset].
  int at(int offset) {
    var low = 0, high = length - 1;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      if (_starts[middle] <= offset) {
        low = middle;
      } else {
        high = middle - 1;
      }
    }
    return low;
  }
}

/// Where [query] occurs in [text], whatever the case.
List<int> findAll(String text, String query, {int most = 10000}) => query.isEmpty
    ? const []
    : [for (final m in RegExp(RegExp.escape(query), caseSensitive: false).allMatches(text).take(most)) m.start];

/// A body as text, and laid out if it is JSON or, by its [contentType], code or
/// markup. [shown] is JSON to show for a
/// body that is not text.
class TextBody {
  /// Only a [request] is looked at for a GraphQL query.
  TextBody(Uint8List bytes, {String? shown, bool request = false, String contentType = ''})
    : plain = Lines(utf8.decode(bytes, allowMalformed: true)) {
    if (shown != null) {
      if (indentJson(shown) case final text?) pretty = Lines(text, json: true);
      return;
    }
    final start = plain.text.trimLeft();
    if (start.startsWith('{') || start.startsWith('[')) {
      if (indentJson(plain.text) case final text?) pretty = Lines(text, json: true);
    }
    if (pretty == null) {
      if (syntaxOf(contentType) case final syntax?) code = layOut(plain.text, syntax);
      if (code case final code?) pretty = Lines(code.text, brackets: code.brackets);
      return;
    }
    if (!request) return;
    if (readGraphQL(plain.text) case final text?) query = Lines(text, json: true);
  }

  final Lines plain;

  /// The colours of [pretty], unless it is JSON.
  CodeText? code;
  Lines? pretty, query;

  /// The list of objects in it, if it is JSON that has one to show. Whoever reads
  /// a long body aside should ask for it there.
  late final JsonTable? table = code == null && pretty != null ? JsonTable.read(pretty!.text) : null;

  /// Line [i] of [pretty] in coloured parts.
  List<(CodePart?, String)> parts(int i) => switch (code) {
    null => jsonParts(pretty![i]),
    final code => code.parts(pretty!.start(i), pretty!.start(i) + pretty![i].length),
  };
}

/// How much of a body the app loads: once it is complete, while it still
/// grows, and at most for editing.
const shownLimit = 16000000, liveLimit = 1000000, editLimit = 1000000;

/// One field of a submitted form. A file has its name in [file] and its size
/// instead of a value.
class FormPart {
  FormPart(this.name, this.value, {this.file, this.size = 0});
  final String name, value;
  final String? file;
  final int size;
}

/// Reads a form by its content type. Returns null if it is none.
List<FormPart>? parseForm(String contentType, Uint8List body) {
  final type = contentType.toLowerCase();
  if (type.startsWith('application/x-www-form-urlencoded')) {
    String decode(String s) {
      try {
        return Uri.decodeQueryComponent(s);
      } on Object {
        return s; // a stray percent sign
      }
    }

    return [
      for (final part in utf8.decode(body, allowMalformed: true).trim().split('&'))
        if (part.isNotEmpty)
          if (part.indexOf('=') case final at when at >= 0)
            FormPart(decode(part.substring(0, at)), decode(part.substring(at + 1)))
          else
            FormPart(decode(part), ''),
    ];
  }
  if (!type.startsWith('multipart/form-data')) return null;
  final found = RegExp(r'boundary=(?:"([^"]+)"|([^;\s]+))', caseSensitive: false).firstMatch(contentType);
  final boundary = found?[1] ?? found?[2];
  if (boundary == null) return null;
  final text = latin1.decode(body); // one character for every byte
  final out = <FormPart>[];
  for (final part in '\r\n$text'.split('\r\n--$boundary').skip(1)) {
    final head = part.indexOf('\r\n\r\n');
    if (part.startsWith('--') || head < 0) continue;
    final header = utf8.decode(latin1.encode(part.substring(0, head)), allowMalformed: true);
    String? parameter(String name) => RegExp('[;\\s]$name="([^"]*)"', caseSensitive: false).firstMatch(header)?[1];
    final value = part.substring(head + 4), file = parameter('filename');
    out.add(
      FormPart(
        parameter('name') ?? '',
        file == null ? utf8.decode(latin1.encode(value), allowMalformed: true) : '',
        file: file,
        size: value.length,
      ),
    );
  }
  return out;
}
