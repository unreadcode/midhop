import 'dart:io';
import 'dart:math';

import 'request_parts.dart';

/// A piece of a body: a text, or a file if it has a path.
typedef Piece = ({String text, String file});

/// A line that stands for what is in a file. After "<@", the file has
/// variables.
final _fileLine = RegExp(r'^<(@?)[ \t]+(\S.*?)\s*$');

/// The file that is a whole body, or null if it is something else.
String? fileOfBody(String body) {
  final m = _fileLine.firstMatch(body);
  return m == null || m[1]!.isNotEmpty ? null : m[2];
}

String bodyOfFile(String path) => path.trim().isEmpty ? '' : '< ${path.trim()}';

final _boundary = RegExp(r'boundary="?([^";,]+)"?', caseSensitive: false);

String boundaryOf(String type) => _boundary.firstMatch(type)?[1]?.trim() ?? '';

String newBoundary() {
  final random = Random.secure();
  return 'midhop-${[for (var i = 0; i < 16; i++) random.nextInt(16).toRadixString(16)].join()}';
}

bool isMultipart(String type) => type.trimLeft().toLowerCase().startsWith('multipart/');

/// Where the lines are that stand for files: a whole body, or a whole part.
Iterable<int> _fileLines(List<String> lines, {required bool multipart}) sync* {
  if (!multipart) {
    if (lines.length == 1 && _fileLine.hasMatch(lines.single)) yield 0;
    return;
  }
  final start = lines.first.trimRight();
  if (!start.startsWith('--') || start.length < 3) return;
  for (var i = 2; i < lines.length; i++) {
    if (_fileLine.hasMatch(lines[i]) &&
        lines[i - 1].trim().isEmpty &&
        (i + 1 == lines.length || lines[i + 1].startsWith(start))) {
      yield i;
    }
  }
}

/// The files that a body names, as they are written.
List<String> filesIn(String headers, String body) {
  final lines = body.split('\n');
  return [
    for (final i in _fileLines(lines, multipart: isMultipart(headerOf(headerPairs(headers), 'Content-Type'))))
      _fileLine.firstMatch(lines[i])![2]!,
  ];
}

bool isAbsolutePath(String path) =>
    path.startsWith('/') ||
    path.startsWith('{{') ||
    path.startsWith(r'\\') ||
    RegExp(r'^[A-Za-z]:[\\/]').hasMatch(path);

/// The headers and the body as they go out. Only if [files] is set do lines
/// stand for files, which are looked for from [directory] on. [fill] puts
/// variables into a text, [path] into a path.
({String headers, List<Piece> pieces}) bodyToSend(
  String headers,
  String body, {
  required bool files,
  String directory = '',
  String Function(String)? fill,
  String Function(String)? path,
}) {
  fill ??= (s) => s;
  path ??= (s) => s;
  final type = headerOf(headerPairs(headers), 'Content-Type'), multipart = isMultipart(type);
  if (body.isEmpty) return (headers: headers, pieces: const []);
  final lines = body.split('\n'), pieces = <Piece>[];
  final at = files ? {..._fileLines(lines, multipart: multipart)} : const <int>{};
  final text = StringBuffer();
  // The format asks for these line ends, which nobody types.
  void write(String s) => text.write(multipart ? s.replaceAll(RegExp(r'\r?\n'), '\r\n') : s);
  void end() {
    if (text.isNotEmpty) pieces.add((text: text.toString(), file: ''));
    text.clear();
  }

  // Filled in as a whole, since a variable may be next to a line end.
  var from = 0;
  void upTo(int to, {required bool last}) {
    if (from < to) write(fill!(lines.sublist(from, to).join('\n')) + (last ? '' : '\n'));
  }

  for (final i in at) {
    upTo(i, last: false);
    final m = _fileLine.firstMatch(lines[i])!, name = path(m[2]!);
    final whole = directory.isEmpty || isAbsolutePath(name)
        ? name
        : Uri.directory(directory).resolveUri(Uri.file(name)).toFilePath();
    if (m[1]!.isEmpty) {
      end();
      pieces.add((text: '', file: whole));
    } else {
      text.write(fill(File(whole).readAsStringSync()));
    }
    if (i < lines.length - 1) write('\n');
    from = i + 1;
  }
  upTo(lines.length, last: true);
  if (multipart) {
    if (text.isNotEmpty && !text.toString().endsWith('\n')) text.write('\r\n');
    // What separates the parts counts, not what a header says of it.
    final start = lines.first.trimRight();
    if (start.startsWith('--') && start.length > 2 && boundaryOf(type) != start.substring(2)) {
      final now = 'boundary=${start.substring(2)}';
      headers = headerLines(
        setHeader(
          headerPairs(headers),
          'Content-Type',
          _boundary.hasMatch(type)
              ? type.replaceFirst(_boundary, now)
              : '${type.replaceFirst(RegExp(r'[;\s]+$'), '')}; $now',
        ),
      );
    }
  }
  end();
  return (headers: headers, pieces: pieces);
}

final _nameQuoted = RegExp(r'[;\s]name="([^"]*)"', caseSensitive: false);
final _namePlain = RegExp(r'[;\s]name=([^";\s]+)', caseSensitive: false);

// As browsers do it.
String _quote(String s) => s.replaceAll('\r', '%0D').replaceAll('\n', '%0A').replaceAll('"', '%22');
String _unquote(String s) => s.replaceAll('%0D', '\r').replaceAll('%0A', '\n').replaceAll('%22', '"');

/// The rows of a multipart form, or null if the text is not a whole one.
List<Pair>? multipartPairs(String body) {
  if (body.trim().isEmpty) return [];
  final lines = [for (final l in body.split('\n')) l.endsWith('\r') ? l.substring(0, l.length - 1) : l];
  while (lines.last.trim().isEmpty) {
    lines.removeLast();
  }
  final start = lines.first.trimRight();
  if (!start.startsWith('--') || start.length < 3 || lines.last.trimRight() != '$start--') return null;
  final out = <Pair>[];
  for (var from = 0; from < lines.length - 1;) {
    var to = from + 1;
    while (to < lines.length - 1 && lines[to].trimRight() != start) {
      to++;
    }
    final part = lines.sublist(from + 1, to), gap = part.indexWhere((l) => l.trim().isEmpty);
    if (gap < 0) return null;
    final about = headerOf(headerPairs(part.take(gap).join('\n')), 'Content-Disposition');
    final name = (_nameQuoted.firstMatch(about) ?? _namePlain.firstMatch(about))?[1];
    if (name == null) return null;
    final content = part.skip(gap + 1).join('\n'), file = fileOfBody(content);
    out.add(Pair.part(_unquote(name), file ?? content, part.join('\n'), file: file != null));
    from = to;
  }
  return out;
}

/// Whether a text among the rows would be read as something else.
bool misread(List<Pair> pairs) => pairs.any(
  (p) =>
      p.on &&
      !p.file &&
      !p.blank &&
      (_fileLine.hasMatch(p.value) || RegExp('^--midhop-', multiLine: true).hasMatch(p.value)),
);

String multipartText(List<Pair> pairs, String boundary) {
  final parts = [
    for (final p in pairs)
      if (p.on && !p.blank) p.raw ?? partText(p),
  ];
  return parts.isEmpty ? '' : [for (final p in parts) '--$boundary\n$p\n', '--$boundary--'].join();
}

/// A part as it is written, maybe with a [type] of its own.
String partText(Pair p, {String type = ''}) {
  final about = 'Content-Disposition: form-data; name="${_quote(p.name)}"';
  if (!p.file) return '$about${type.isEmpty ? '' : '\nContent-Type: $type'}\n\n${p.value.replaceAll('\r\n', '\n')}';
  final path = p.value.trim(), name = path.split(RegExp(r'[/\\]')).last;
  // Without a path yet, it is only an empty one.
  return '$about; filename="${_quote(name)}"\nContent-Type: ${type.isEmpty ? typeOfFile(path) : type}\n\n${bodyOfFile(path)}';
}

/// What a file is, as far as its name tells.
String typeOfFile(String path) =>
    const {
      'avif': 'image/avif',
      'bmp': 'image/bmp',
      'css': 'text/css',
      'csv': 'text/csv',
      'gif': 'image/gif',
      'gz': 'application/gzip',
      'heic': 'image/heic',
      'htm': 'text/html',
      'html': 'text/html',
      'ico': 'image/x-icon',
      'jpeg': 'image/jpeg',
      'jpg': 'image/jpeg',
      'js': 'text/javascript',
      'json': 'application/json',
      'm4a': 'audio/mp4',
      'md': 'text/markdown',
      'mov': 'video/quicktime',
      'mp3': 'audio/mpeg',
      'mp4': 'video/mp4',
      'pdf': 'application/pdf',
      'png': 'image/png',
      'svg': 'image/svg+xml',
      'tar': 'application/x-tar',
      'txt': 'text/plain',
      'wav': 'audio/wav',
      'webm': 'video/webm',
      'webp': 'image/webp',
      'xml': 'application/xml',
      'zip': 'application/zip',
      'docx': 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      'pptx': 'application/vnd.openxmlformats-officedocument.presentationml.presentation',
      'xlsx': 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
    }[path.split('.').last.toLowerCase()] ??
    'application/octet-stream';

/// The text of a body without files, for whoever only shows or sends that.
String textOf(List<Piece> pieces) => pieces.every((p) => p.file.isEmpty) ? pieces.map((p) => p.text).join() : '';

List<Piece> piecesWithFiles(List<Piece> pieces) => pieces.any((p) => p.file.isNotEmpty) ? pieces : const [];
