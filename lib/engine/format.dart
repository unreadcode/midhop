import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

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
/// escapes stay as they were sent. Returns null if [text] is not JSON.
String? indentJson(String text) {
  try {
    jsonDecode(text);
  } on FormatException {
    return null;
  }
  final out = StringBuffer();
  var depth = 0, i = 0;
  void newline() => out.write('\n${'  ' * depth}');
  while (i < text.length) {
    final c = text[i];
    switch (c) {
      case '"':
        var end = i + 1;
        while (text[end] != '"') {
          end += text[end] == r'\' ? 2 : 1;
        }
        out.write(text.substring(i, end + 1));
        i = end;
      case '{' || '[':
        var next = i + 1;
        while (' \t\r\n'.contains(text[next])) {
          next++;
        }
        out.write(c);
        if (text[next] == '}' || text[next] == ']') {
          out.write(text[next]);
          i = next;
        } else {
          depth++;
          newline();
        }
      case '}' || ']':
        depth--;
        newline();
        out.write(c);
      case ',':
        out.write(c);
        newline();
      case ':':
        out.write(': ');
      case ' ' || '\t' || '\r' || '\n':
        break;
      default:
        out.write(c);
    }
    i++;
  }
  return out.toString();
}

enum JsonPart { name, text, value, mark }

final _jsonToken = RegExp(r'"(?:[^"\\]|\\.)*"|-?\d[\d.eE+-]*|\b(?:true|false|null)\b');

/// Splits one line of indented JSON for colouring.
List<(JsonPart, String)> jsonParts(String line) {
  final out = <(JsonPart, String)>[];
  var at = 0;
  for (final m in _jsonToken.allMatches(line)) {
    if (m.start > at) out.add((JsonPart.mark, line.substring(at, m.start)));
    final token = m[0]!;
    final part = !token.startsWith('"')
        ? JsonPart.value
        : line.startsWith(':', m.end)
        ? JsonPart.name
        : JsonPart.text;
    out.add((part, token));
    at = m.end;
  }
  if (at < line.length) out.add((JsonPart.mark, line.substring(at)));
  return out;
}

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

/// Cuts text into pieces short enough to lay out one at a time.
List<String> splitLines(String text) {
  const longest = 1000;
  return [
    for (final line in const LineSplitter().convert(text))
      if (line.length <= longest)
        line
      else
        for (var i = 0; i < line.length; i += longest) line.substring(i, min(i + longest, line.length)),
  ];
}

/// How much of a body the app loads.
const shownLimit = 1000000;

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
