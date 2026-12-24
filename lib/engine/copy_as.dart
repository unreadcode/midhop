import 'code.dart';
import 'curl.dart';
import 'http_file.dart';
import 'request_parts.dart';
import 'upload.dart';

/// Neither curl nor a program could send the request as it is.
class NotWritable implements Exception {}

/// Whether a kept request can be written as a command. A WebSocket cannot.
bool canBeCurl(Saved r) => r.method != 'WEBSOCKET' && !isSocketUrl(r.url);

/// Whether it can be a program, too. A form with files would need another
/// library in most languages.
bool canBeCode(Saved r) =>
    canBeCurl(r) &&
    !(r.files &&
        isMultipart(headerOf(headerPairs(r.headers), 'Content-Type')) &&
        filesIn(r.headers, r.body).isNotEmpty);

/// The fields that go out. The engine works out the others anew.
List<(String, String)> _fields(Ready r) => [
  for (final p in headerPairs(r.headers))
    if (!p.name.startsWith(':') && !isPerMessage(p.name)) (p.name, p.value),
];

String _url(Ready r) {
  if (isSocketUrl(r.url)) throw NotWritable(); // which only its variables told
  return r.url.trim().replaceAll(' ', '%20');
}

/// A request as a program that sends it.
String codeFrom(Language language, Ready r) {
  final file = r.pieces.firstOrNull?.file ?? '';
  if (r.pieces.length > 1) throw NotWritable();
  return toCode(
    language,
    method: r.method,
    url: _url(r),
    headers: _fields(r),
    body: file.isEmpty ? r.body : null,
    file: file,
  );
}

/// A request as a command that sends it. Files are read when it runs.
String curlFrom(Ready r) {
  var fields = _fields(r);
  final form = _form(r), data = <(String, String)>[];
  if (form != null) {
    // curl chooses its own boundary.
    fields = [
      for (final f in fields)
        if (f.$1.toLowerCase() != 'content-type') f,
    ];
    data.addAll(form);
  } else {
    if (r.pieces.length > 1) throw NotWritable();
    final file = r.pieces.firstOrNull?.file ?? '', hasBody = file.isNotEmpty || r.body.isNotEmpty;
    // Or curl says that it is a form.
    if (hasBody && !fields.any((f) => f.$1.toLowerCase() == 'content-type')) data.add(('-H', 'Content-Type:'));
    if (file.isNotEmpty) data.add(('--data-binary', '@$file'));
  }
  return toCurl(method: r.method, url: _url(r), headers: fields, body: form == null ? r.body : '', data: data);
}

final _formType = RegExp(r'^multipart/form-data\s*;\s*boundary=("[^"]+"|[^\s";,]+)\s*$', caseSensitive: false);
final _about = RegExp(r'^form-data(?:\s*;\s*(?:file)?name=(?:"[^"]*"|[^\s";]+))+$', caseSensitive: false);
final _nameOf = RegExp(r'[;\s](name|filename)=(?:"([^"]*)"|([^\s";]+))', caseSensitive: false);
final _type = RegExp(r'^[^\s/;,"]+/[^\s;,"]+(?:;\s*[\w-]+=[\w.+-]+)*$');

/// The options for a form in parts, or null if they cannot say all of it.
List<(String, String)>? _form(Ready r) {
  final type = headerOf(headerPairs(r.headers), 'Content-Type');
  if (!_formType.hasMatch(type)) return null;
  // A mark for each file, which no argument could have in it.
  final all = StringBuffer('\r\n');
  if (r.body.contains('\x00') || r.pieces.any((p) => p.text.contains('\x00'))) return null;
  all.write(r.body);
  for (final (i, p) in r.pieces.indexed) {
    all.write(p.file.isEmpty ? p.text : '\x00$i\x00');
  }
  final parts = '$all'.split('\r\n--${boundaryOf(type)}');
  if (parts.length < 3 || parts.first.isNotEmpty || parts.last.trimRight() != '--') return null;
  final out = <(String, String)>[];
  for (final part in parts.sublist(1, parts.length - 1)) {
    final gap = part.indexOf('\r\n\r\n');
    if (!part.startsWith('\r\n') || gap < 2) return null;
    final option = _option(headerPairs(part.substring(2, gap)), part.substring(gap + 4), r.pieces);
    if (option == null) return null;
    out.add(option);
  }
  return out;
}

(String, String)? _option(List<Pair> headers, String content, List<Piece> pieces) {
  final about = headerOf(headers, 'Content-Disposition'), type = headerOf(headers, 'Content-Type');
  if (headers.length != (type.isEmpty ? 1 : 2) || !_about.hasMatch(about)) return null;
  if (type.isNotEmpty && !_type.hasMatch(type)) return null;
  final names = {
    for (final m in _nameOf.allMatches(about))
      m[1]!.toLowerCase(): (m[2] ?? m[3]!).replaceAll('%0D', '\r').replaceAll('%0A', '\n').replaceAll('%22', '"'),
  };
  final name = names['name'] ?? '', fileName = names['filename'];
  if (name.isEmpty || name.contains('=')) return null;
  final mark = RegExp('^\x00(\\d+)\x00\$').firstMatch(content);
  if (mark == null && content.contains('\x00')) return null;
  if (mark == null && type.isEmpty && fileName == null) return ('--form-string', '$name=$content');
  final path = mark == null ? '' : pieces[int.parse(mark[1]!)].file;
  final value = mark == null
      ? _inQuotes(content)
      // "@" always gives a name of the file, "<" never does.
      : '${fileName == null ? '<' : '@'}${path.contains(RegExp(r'[;,"]|^\s|\s$')) ? _inQuotes(path) : path}';
  final known = fileName == null || mark != null && fileName == path.split(RegExp(r'[/\\]')).last;
  return ('-F', '$name=$value${type.isEmpty ? '' : ';type=$type'}${known ? '' : ';filename=${_inQuotes(fileName)}'}');
}

/// The way curl itself quotes, within the quotes of the shell.
String _inQuotes(String s) => '"${s.replaceAllMapped(RegExp(r'["\\]'), (m) => '\\${m[0]}')}"';
