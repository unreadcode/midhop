import 'dart:convert';

import 'models.dart';
import 'request_parts.dart';
import 'upload.dart';

/// A request to be sent, before it is a record.
class Draft {
  Draft({this.method = 'GET', this.url = '', this.headers = const [], this.body = '', this.files = false});

  final String method;
  final String url;
  final List<(String, String)> headers;
  final String body;

  /// Whether lines of the body stand for files.
  final bool files;

  String get headerText => [for (final (name, value) in headers) '$name: $value'].join('\n');
}

/// Why a command could not be read. The message names the culprit.
class CurlError implements Exception {
  CurlError(this.what);
  final String what;
}

/// Splits a command the way a POSIX shell does, without running anything. It
/// ends where the shell would start another command or redirect the output.
List<String> shellWords(String s) {
  final out = <String>[];
  final word = StringBuffer();
  var started = false, i = 0;
  void end() {
    if (started) out.add(word.toString());
    word.clear();
    started = false;
  }

  while (i < s.length) {
    final c = s[i];
    switch (c) {
      case ' ' || '\t' || '\n' || '\r':
        end();
      case r'\':
        i++;
        if (i < s.length && s[i] == '\r') i++;
        if (i < s.length && s[i] != '\n') {
          word.write(s[i]);
          started = true;
        }
      case "'":
        started = true;
        final close = s.indexOf("'", i + 1);
        if (close < 0) throw CurlError("'");
        word.write(s.substring(i + 1, close));
        i = close;
      case r'$' when s.startsWith(r"$'", i):
        started = true;
        i = _ansi(s, i + 2, word);
      case '"':
        started = true;
        for (i++; i < s.length && s[i] != '"'; i++) {
          if (s[i] == r'\' && i + 1 < s.length && '"\\\$`\n'.contains(s[i + 1])) {
            i++;
            if (s[i] == '\n') continue;
          }
          word.write(s[i]);
        }
        if (i >= s.length) throw CurlError('"');
      case '|' || '>' || '<':
        if (RegExp(r'^\d$').hasMatch(word.toString())) started = false; // "2>"
        end();
        return out;
      case '&' || ';':
        // Inside a word it is more likely an address that lacks its quotes.
        if (i + 1 < s.length && !' \t\r\n&'.contains(s[i + 1])) throw CurlError(c);
        end();
        return out;
      default:
        started = true;
        word.write(c);
    }
    i++;
  }
  end();
  return out;
}

/// Reads the inside of $'…', which browsers use for unusual characters.
/// Returns where it ends.
int _ansi(String s, int i, StringBuffer out) {
  const plain = {
    'n': '\n',
    't': '\t',
    'r': '\r',
    'a': '\x07',
    'b': '\b',
    'f': '\f',
    'v': '\v',
    'e': '\x1b',
    '0': '\x00',
  };
  for (; i < s.length && s[i] != "'"; i++) {
    if (s[i] != r'\' || i + 1 >= s.length) {
      out.write(s[i]);
      continue;
    }
    final c = s[++i];
    final digits = switch (c) {
      'x' => 2,
      'u' => 4,
      'U' => 8,
      _ => 0,
    };
    if (digits == 0) {
      out.write(plain[c] ?? c);
      continue;
    }
    final hex = RegExp('[0-9a-fA-F]{1,$digits}').matchAsPrefix(s, i + 1)?[0];
    if (hex == null) throw CurlError('\\$c');
    out.write(
      c == 'u' ? String.fromCharCode(int.parse(hex, radix: 16)) : String.fromCharCodes([int.parse(hex, radix: 16)]),
    );
    i += hex.length;
  }
  if (i >= s.length) throw CurlError(r"$'");
  return i;
}

const _short = {
  'X': '--request',
  'H': '--header',
  'd': '--data',
  'A': '--user-agent',
  'e': '--referer',
  'b': '--cookie',
  'u': '--user',
  'r': '--range',
  'F': '--form',
  'G': '--get',
  'I': '--head',
  'o': '--output',
  'm': '--max-time',
  'x': '--proxy',
  'w': '--write-out',
  'c': '--cookie-jar',
  'D': '--dump-header',
};

const _withValue = {
  '--request',
  '--header',
  '--data',
  '--data-ascii',
  '--data-binary',
  '--data-raw',
  '--data-urlencode',
  '--json',
  '--form',
  '--form-string',
  '--user-agent',
  '--referer',
  '--cookie',
  '--user',
  '--range',
  '--url',
};

// These do not change what is sent, or not in a way that matters here.
const _ignoredWithValue = {
  '--output',
  '--output-dir',
  '--max-time',
  '--connect-timeout',
  '--retry',
  '--retry-delay',
  '--retry-max-time',
  '--proxy',
  '--cacert',
  '--capath',
  '--write-out',
  '--cookie-jar',
  '--resolve',
  '--connect-to',
  '--max-redirs',
  '--noproxy',
  '--dump-header',
  '--limit-rate',
  '--ciphers',
  '--tls-max',
  '--keepalive-time',
  '--stderr',
  '--trace',
  '--trace-ascii',
};
const _ignoredShort = 'sSLkivfgjNOJ#012346';
const _ignored = {
  '--ignore-content-length',
  '--silent',
  '--show-error',
  '--location',
  '--insecure',
  '--include',
  '--verbose',
  '--fail',
  '--fail-with-body',
  '--globoff',
  '--progress-bar',
  '--remote-name',
  '--remote-header-name',
  '--http1.0',
  '--http1.1',
  '--http2',
  '--http2-prior-knowledge',
  '--http3',
  '--http3-only',
  '--tlsv1',
  '--tlsv1.0',
  '--tlsv1.1',
  '--tlsv1.2',
  '--tlsv1.3',
  '--ipv4',
  '--ipv6',
  '--basic',
  '--path-as-is',
  '--create-dirs',
  '--retry-all-errors',
  '--retry-connrefused',
  '--ssl-no-revoke',
  '--no-buffer',
  '--no-keepalive',
  '--no-progress-meter',
};

/// A path that has characters which mean something to curl.
final _quotedPath = RegExp(r'^@"((?:[^"\\]|\\.)*)"(?:;type=[^;]*)?$');

/// Reads a curl command as browsers and API documentation offer them. What it
/// does not know is an error: guessing would send something else.
Draft parseCurl(String command) {
  final words = shellWords(command.trim());
  if (words.isEmpty || !RegExp(r'(^|/)curl(\.exe)?$').hasMatch(words.first)) throw CurlError('curl');
  var method = '', url = '';
  var get = false, json = false;
  final headers = <(String, String)>[], data = <String>[], form = <Pair>[];
  var file = '';
  final without = <String>{};
  bool has(String name) => without.contains(name) || headers.any((h) => h.$1.toLowerCase() == name);
  void address(String s) {
    if (url.isNotEmpty) throw CurlError(s); // one request at a time
    url = s;
  }

  final rest = words.iterator..moveNext();
  String next(String option) => rest.moveNext() ? rest.current : throw CurlError(option);
  void apply(String option, String Function() value) {
    // Would need the file.
    String content(String v) => v.startsWith('@') ? throw CurlError('$option $v') : v;
    switch (option) {
      case '--request':
        method = value();
      case '--header':
        final h = value(), at = h.indexOf(':');
        if (h.startsWith('@')) throw CurlError('$option $h');
        if (at > 0 && h.substring(at + 1).trim().isEmpty) {
          without.add(h.substring(0, at).trim().toLowerCase()); // not even what curl adds on its own
        } else if (at > 0) {
          headers.add((h.substring(0, at).trim(), h.substring(at + 1).trim()));
        } else if (h.endsWith(';')) {
          headers.add((h.substring(0, h.length - 1), ''));
        }
      case '--data-binary':
        final v = value();
        if (v.startsWith('@') && isAbsolutePath(v.substring(1)) && data.isEmpty && file.isEmpty) {
          file = v.substring(1);
        } else {
          data.add(content(v));
        }
      case '--data' || '--data-ascii':
        data.add(content(value()));
      case '--form' || '--form-string':
        final v = value(), at = v.indexOf('=');
        if (at < 1) throw CurlError('$option $v');
        final name = v.substring(0, at);
        final to = v.substring(at + 1);
        if (option == '--form' && to.startsWith(RegExp('[@<]'))) {
          // Its type is told from its name. Where the command would have run
          // is not known.
          final quoted = _quotedPath.firstMatch(to)?[1]?.replaceAllMapped(RegExp(r'\\(["\\])'), (m) => m[1]!);
          final path = quoted ?? to.substring(1).replaceFirst(RegExp(r';type=[^;]*$'), '');
          if (to.startsWith('<') || !isAbsolutePath(path) || quoted == null && path.contains(';')) {
            throw CurlError('$option $v');
          }
          form.add(Pair(name, path, file: true));
        } else {
          if (option == '--form' && to.contains(';type=')) throw CurlError('$option $v');
          form.add(Pair(name, to));
        }
      case '--data-raw':
        data.add(value());
      case '--data-urlencode':
        final v = content(value()), at = v.indexOf('=');
        final name = at < 1 ? '' : v.substring(0, at + 1);
        data.add('$name${Uri.encodeQueryComponent(v.substring(at + 1))}');
      case '--json':
        json = true;
        data.add(content(value()));
      case '--user-agent':
        headers.add(('User-Agent', value()));
      case '--referer':
        headers.add(('Referer', value()));
      case '--cookie':
        final v = value();
        if (!v.contains('=')) throw CurlError('$option $v'); // a file
        headers.add(('Cookie', v));
      case '--user':
        headers.add(('Authorization', 'Basic ${base64.encode(utf8.encode(value()))}'));
      case '--range':
        headers.add(('Range', 'bytes=${value()}'));
      case '--url':
        address(value());
      case '--get':
        get = true;
      case '--head':
        method = 'HEAD';
      case '--compressed':
        if (!has('accept-encoding')) headers.add(('Accept-Encoding', 'gzip, deflate, br, zstd'));
      case _ when _ignoredWithValue.contains(option):
        value();
      case _ when !_ignored.contains(option):
        throw CurlError(option);
    }
  }

  while (rest.moveNext()) {
    final w = rest.current;
    if (w.startsWith('--')) {
      final at = w.indexOf('='), name = at < 0 ? w : w.substring(0, at);
      if (at > 0 && !_withValue.contains(name) && !_ignoredWithValue.contains(name)) throw CurlError(w);
      apply(name, () => at < 0 ? next(name) : w.substring(at + 1));
    } else if (w.startsWith('-') && w.length > 1) {
      // Several letters may share a dash; the rest after an option that takes
      // a value is that value: "-sXPOST".
      for (var i = 1; i < w.length; i++) {
        final name = _short[w[i]];
        if (name == null) {
          if (!_ignoredShort.contains(w[i])) throw CurlError('-${w[i]}');
          continue;
        }
        final from = i + 1;
        apply(name, () {
          i = w.length;
          return from < w.length ? w.substring(from) : next('-${w[from - 1]}');
        });
      }
    } else {
      address(w);
    }
  }
  if (url.isEmpty) throw CurlError('URL');
  if (!url.contains('://')) url = 'http://$url'; // as curl does
  if (file.isNotEmpty && data.isNotEmpty || form.isNotEmpty && (file.isNotEmpty || data.isNotEmpty) || misread(form)) {
    throw CurlError(form.isEmpty ? '@$file' : '-F');
  }
  if (form.isNotEmpty) {
    final boundary = newBoundary();
    headers
      ..removeWhere((h) => h.$1.toLowerCase() == 'content-type')
      ..add(('Content-Type', 'multipart/form-data; boundary=$boundary'));
    return Draft(
      method: method.isEmpty ? 'POST' : method,
      url: url,
      headers: headers,
      body: multipartText(form, boundary),
      files: true,
    );
  }
  if (file.isNotEmpty) {
    if (get) throw CurlError('@$file');
    if (!has('content-type')) headers.add(('Content-Type', 'application/x-www-form-urlencoded')); // as curl does
    return Draft(
      method: method.isEmpty ? 'POST' : method,
      url: url,
      headers: headers,
      body: bodyOfFile(file),
      files: true,
    );
  }
  var body = data.join(json ? '' : '&');
  if (get && body.isNotEmpty) {
    url += (url.contains('?') ? '&' : '?') + body;
    body = '';
  }
  if (data.isNotEmpty && !get && !has('content-type')) {
    headers.add(('Content-Type', json ? 'application/json' : 'application/x-www-form-urlencoded'));
  }
  if (json && !has('accept')) headers.add(('Accept', 'application/json'));
  if (method.isEmpty) method = data.isNotEmpty && !get ? 'POST' : 'GET';
  return Draft(method: method, url: url, headers: headers, body: body);
}

/// Fields that belong to one connection or are worked out anew.
const _perMessage = {
  'connection',
  'content-length',
  'expect',
  'http2-settings',
  'keep-alive',
  'proxy-authorization',
  'proxy-connection',
  'sec-websocket-accept',
  'sec-websocket-extensions',
  'sec-websocket-key',
  'sec-websocket-version',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
};

bool isPerMessage(String name) => _perMessage.contains(name.toLowerCase());

/// The fields of a captured request that are worth sending again.
List<(String, String)> fieldsToSend(Detail d, List<(String, String)> captured) {
  final host = Uri.tryParse(d.url)?.authority ?? '';
  return [
    for (final (name, value) in captured)
      if (name.isEmpty || _perMessage.contains(name.toLowerCase()))
        ...[]
      else if (name == ':authority' || name.toLowerCase() == 'host')
        if (value == host) ...[] else ('Host', value)
      else if (!name.startsWith(':'))
        (name, value),
  ];
}

String _quote(String s) {
  // zsh replaces a word such as "=ls".
  if (RegExp(r'^[\w@%+:,./-][\w@%+=:,./-]*$').hasMatch(s)) return s;
  if (s.contains('\r')) {
    // A terminal would take it for the Return key. "!" is special in there.
    const codes = {r'\': r'\\', "'": r"\'", '\n': r'\n', '\r': r'\r', '\t': r'\t', '!': r'\x21'};
    return "\$'${s.replaceAllMapped(RegExp("[\\\\'\n\r\t!]"), (m) => codes[m[0]]!)}'";
  }
  return "'${s.replaceAll("'", r"'\''")}'";
}

/// Writes a command for a POSIX shell. [body] is null if it is not text.
/// Instead of it, [data] has options with their values.
String toCurl({
  required String method,
  required String url,
  required List<(String, String)> headers,
  required String? body,
  List<(String, String)> data = const [],
}) {
  final hasBody = body == null || body.isNotEmpty || data.isNotEmpty;
  final compressed = headers.any((h) => h.$1.toLowerCase() == 'accept-encoding');
  return [
    [
      'curl',
      // With a body, it would wait for that of the answer until the server ends
      // the connection.
      if (method == 'HEAD')
        hasBody ? "-i -X HEAD --ignore-content-length -H 'Connection: close'" : '-I'
      else if (method != (hasBody ? 'POST' : 'GET'))
        '-X ${_quote(method)}',
      if (url.contains(RegExp(r'[\[\]{}]'))) '-g', // or curl expands them
      _quote(url),
    ].join(' '),
    for (final (name, value) in headers)
      if (name.toLowerCase() != 'accept-encoding') '-H ${_quote(value.isEmpty ? '$name;' : '$name: $value')}',
    if (compressed) '--compressed',
    for (final (option, value) in data) '$option ${_quote(value)}',
    if (body == null) '--data-binary @body.bin' else if (body.isNotEmpty) '--data-raw ${_quote(body)}',
  ].join(' \\\n  ');
}
