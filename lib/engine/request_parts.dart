import 'dart:convert';

import 'curl.dart';
import 'format.dart';
import 'models.dart';

/// A name with a value in the address, the headers or a form. It is only sent
/// while it is [on].
class Pair {
  const Pair(this.name, this.value, {this.on = true, this.file = false}) : raw = null;
  const Pair._(this.name, this.value, this.raw) : on = true, file = false;
  const Pair._as(this.name, this.value, this.raw, {required this.on, required this.file});

  /// A part of a multipart form, with its own headers.
  const Pair.part(this.name, this.value, this.raw, {required this.file}) : on = true;

  final String name, value;
  final bool on;

  /// Whether the value is the path of a file to send.
  final bool file;

  /// How it was written, so that what nobody changed stays as it is.
  final String? raw;

  Pair change({String? name, String? value, bool? on, bool? file}) => Pair._as(
    name ?? this.name,
    value ?? this.value,
    name != null && name != this.name || value != null && value != this.value || file != null && file != this.file
        ? null
        : raw,
    on: on ?? this.on,
    file: file ?? this.file,
  );

  bool get blank => name.isEmpty && value.isEmpty && !file;

  String get encoded => raw ?? '${_encode(name)}=${_encode(value)}';

  static final _variable = RegExp(r'\{\{[^{}]*\}\}');

  /// Variables get their values later.
  static String _encode(String s) =>
      s.splitMapJoin(_variable, onMatch: (m) => m[0]!, onNonMatch: Uri.encodeQueryComponent);
}

/// The headers for a body that is given as text, and so not compressed any more.
String withoutEncoding(String headers) =>
    headers.split('\n').where((l) => !l.trimLeft().toLowerCase().startsWith('content-encoding:')).join('\n');

/// Reads "a=1&b=2".
List<Pair> pairsOf(String encoded) {
  String decode(String s) {
    try {
      return Uri.decodeQueryComponent(s);
    } on Object {
      return s; // a stray percent sign
    }
  }

  return [
    for (final part in encoded.split('&'))
      if (part.isNotEmpty)
        if (part.indexOf('=') case final at when at >= 0)
          Pair._(decode(part.substring(0, at)), decode(part.substring(at + 1)), part)
        else
          Pair._(decode(part), '', part),
  ];
}

String encodePairs(Iterable<Pair> pairs) => [
  for (final p in pairs)
    if (p.on && !p.blank) p.encoded,
].join('&');

/// [now] along with the pairs of [before] that were turned off, each after the
/// one it followed.
List<Pair> keepOff(List<Pair> before, List<Pair> now) {
  final out = [...now];
  for (final (i, p) in before.indexed) {
    if (!p.on) out.insert(i < out.length ? i : out.length, p);
  }
  return out;
}

(String, String, String) _splitQuery(String url) {
  final hash = url.indexOf('#'), end = hash < 0 ? url.length : hash, at = url.substring(0, end).indexOf('?');
  return at < 0
      ? (url.substring(0, end), '', url.substring(end))
      : (url.substring(0, at), url.substring(at + 1, end), url.substring(end));
}

String queryOf(String url) => _splitQuery(url).$2;

String withQuery(String url, String query) {
  final (before, _, after) = _splitQuery(url);
  return '$before${query.isEmpty ? '' : '?$query'}$after';
}

/// Headers as they are written, one field per line.
List<Pair> headerPairs(String text) => [
  for (final line in const LineSplitter().convert(text))
    if (line.trim().isNotEmpty)
      if (line.indexOf(':', 1) case final at when at > 0)
        Pair(line.substring(0, at).trim(), line.substring(at + 1).trim())
      else
        Pair(line.trim(), ''),
];

String headerLines(Iterable<Pair> pairs) => [
  for (final p in pairs)
    if (p.on && !p.blank) '${p.name.trim()}: ${p.value.trim()}',
].join('\n');

String headerOf(List<Pair> pairs, String name) =>
    pairs.where((p) => p.on && p.name.toLowerCase() == name.toLowerCase()).firstOrNull?.value ?? '';

/// Sets a field in its place, or takes it out if [value] is null.
List<Pair> setHeader(List<Pair> pairs, String name, String? value) {
  final at = pairs.indexWhere((p) => p.on && p.name.toLowerCase() == name.toLowerCase());
  return [
    for (final (i, p) in pairs.indexed)
      if (i != at) p else if (value != null) p.change(value: value),
    if (at < 0 && value != null) Pair(name, value),
  ];
}

enum AuthKind { none, bearer, basic, other }

/// What the value of an Authorization header says: a token, or a user and a
/// password.
(AuthKind, String, String) authOf(String value) {
  final m = RegExp(r'^(\S+)\s*(.*)$').firstMatch(value.trim());
  if (m == null) return (AuthKind.none, '', '');
  switch (m[1]!.toLowerCase()) {
    case 'bearer':
      return (AuthKind.bearer, m[2]!, '');
    case 'basic':
      if (_inWords.firstMatch(m[2]!) case final w?) return (AuthKind.basic, w[1]!, w[2]!);
      try {
        final text = utf8.decode(base64.decode(base64.normalize(m[2]!))), at = text.indexOf(':');
        if (at >= 0) return (AuthKind.basic, text.substring(0, at), text.substring(at + 1));
      } on FormatException {
        // It may be a variable.
      }
      if (m[2]!.isEmpty) return (AuthKind.basic, '', '');
  }
  return (AuthKind.other, '', '');
}

/// A user with a password as .http files write them. A variable may have
/// spaces.
final _inWords = RegExp(r'^((?:\{\{[^{}]*\}\}|\S)+)\s+(\S.*)$');

/// With variables, it can only be encoded once they have their values.
String basicAuth(String user, String password) =>
    '$user$password'.contains('{{') && user.isNotEmpty && password.isNotEmpty
    ? 'Basic $user $password'
    : 'Basic ${base64.encode(utf8.encode('$user:$password'))}';

/// Encodes a user with a password that a header has in words.
String encodeBasic(String headers) => headers.replaceAllMapped(
  RegExp(r'^(authorization:[ \t]*basic)[ \t]+(\S+)[ \t]+(\S.*?)[ \t]*$', caseSensitive: false, multiLine: true),
  (m) => '${m[1]} ${base64.encode(utf8.encode('${m[2]}:${m[3]}'))}',
);

/// Whether an address is that of a WebSocket.
bool isSocketUrl(String url) => RegExp(r'^\s*wss?://', caseSensitive: false).hasMatch(url);

/// Whether a request opened a WebSocket, or tried to.
bool isSocket(Detail d) =>
    d.kind == 'websocket' ||
    d.kind == 'http' &&
        parseHeaders(
          d.requestHeader,
        ).any((h) => h.$1.toLowerCase() == 'upgrade' && h.$2.trim().toLowerCase() == 'websocket');

/// The address to send a captured request to again.
String urlToSend(Detail d) => isSocket(d) ? d.url.replaceFirst(RegExp('^http'), 'ws') : d.url;

String headersToSend(Detail d) => Draft(headers: fieldsToSend(d, parseHeaders(d.requestHeader))).headerText;
