import 'dart:convert';

import 'models.dart';

/// A request to be sent, before it is a record.
class Draft {
  Draft({this.method = 'GET', this.url = '', this.headers = const [], this.body = ''});

  final String method;
  final String url;
  final List<(String, String)> headers;
  final String body;

  String get headerText => [for (final (name, value) in headers) '$name: $value'].join('\n');
}

/// Why a command could not be read. The message names the culprit.
class CurlError implements Exception {
  CurlError(this.what);
  final String what;
}

/// Splits a command the way a POSIX shell does, without running anything.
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

// Options with a value that do not change what is sent, or not in a way that
// matters here.
const _ignoredWithValue = {
  '-o',
  '--output',
  '-m',
  '--max-time',
  '--connect-timeout',
  '--retry',
  '-x',
  '--proxy',
  '--cacert',
  '-w',
  '--write-out',
  '-c',
  '--cookie-jar',
  '--resolve',
  '--max-redirs',
  '--noproxy',
  '-D',
  '--dump-header',
  '--retry-delay',
  '--limit-rate',
};

/// Reads a curl command as browsers and API documentation offer them.
Draft parseCurl(String command) {
  final words = shellWords(command.trim());
  if (words.isEmpty || !RegExp(r'(^|/)curl(\.exe)?$').hasMatch(words.first)) throw CurlError('curl');
  var method = '', url = '';
  var get = false, json = false;
  final headers = <(String, String)>[], data = <String>[];
  bool has(String name) => headers.any((h) => h.$1.toLowerCase() == name);
  // "-XPOST" and "--url=…" carry their value with them.
  final args = <String>[];
  for (final w in words.skip(1)) {
    if (RegExp(r'^-[XHdbAeuFoxmwcD].').hasMatch(w)) {
      args
        ..add(w.substring(0, 2))
        ..add(w.substring(2));
    } else if (RegExp(r'^-[a-zA-Z]{2,}$').hasMatch(w)) {
      args.addAll([for (final c in w.substring(1).split('')) '-$c']); // "-sSL"
    } else if (RegExp(r'^--[a-z0-9.-]+=').hasMatch(w)) {
      final at = w.indexOf('=');
      args
        ..add(w.substring(0, at))
        ..add(w.substring(at + 1));
    } else {
      args.add(w);
    }
  }
  for (var i = 0; i < args.length; i++) {
    final a = args[i];
    String value() => ++i < args.length ? args[i] : throw CurlError(a);
    String content() {
      final v = value();
      if (v.startsWith('@')) throw CurlError('$a $v'); // would need the file
      return v;
    }

    switch (a) {
      case '-X' || '--request':
        method = value();
      case '-H' || '--header':
        final h = value(), at = h.indexOf(':');
        if (at > 0) {
          headers.add((h.substring(0, at).trim(), h.substring(at + 1).trim()));
        } else if (h.endsWith(';')) {
          headers.add((h.substring(0, h.length - 1), ''));
        }
      case '-d' || '--data' || '--data-ascii' || '--data-binary':
        data.add(content());
      case '--data-raw':
        data.add(value());
      case '--data-urlencode':
        final v = content(), at = v.indexOf('=');
        data.add(
          at < 0
              ? Uri.encodeQueryComponent(v)
              : '${v.substring(0, at + 1)}${Uri.encodeQueryComponent(v.substring(at + 1))}'.replaceFirst(
                  RegExp('^='),
                  '',
                ),
        );
      case '--json':
        json = true;
        data.add(content());
      case '-A' || '--user-agent':
        headers.add(('User-Agent', value()));
      case '-e' || '--referer':
        headers.add(('Referer', value()));
      case '-b' || '--cookie':
        final v = value();
        if (!v.contains('=')) throw CurlError('$a $v'); // a file
        headers.add(('Cookie', v));
      case '-u' || '--user':
        headers.add(('Authorization', 'Basic ${base64.encode(utf8.encode(value()))}'));
      case '-G' || '--get':
        get = true;
      case '-I' || '--head':
        method = 'HEAD';
      case '--compressed':
        if (!has('accept-encoding')) headers.add(('Accept-Encoding', 'gzip, deflate, br, zstd'));
      case '--url':
        url = value();
      case '-F' || '--form' || '--form-string' || '-T' || '--upload-file' || '-K' || '--config':
        throw CurlError(a);
      case _ when _ignoredWithValue.contains(a):
        value();
      case _ when a.startsWith('-') && a.length > 1:
        break; // -s, -k, -L and other switches
      default:
        url = a;
    }
  }
  if (url.isEmpty) throw CurlError('URL');
  if (!url.contains('://')) url = 'http://$url'; // as curl does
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
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
};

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
  if (RegExp(r'^[\w@%+=:,./-]+$').hasMatch(s)) return s;
  return "'${s.replaceAll("'", r"'\''")}'";
}

/// Writes a command for a POSIX shell. [body] is null if it is not text.
String toCurl({
  required String method,
  required String url,
  required List<(String, String)> headers,
  required String? body,
}) {
  final hasBody = body == null || body.isNotEmpty;
  final compressed = headers.any((h) => h.$1.toLowerCase() == 'accept-encoding');
  return [
    [
      'curl',
      if (method == 'HEAD') '-I' else if (method != (hasBody ? 'POST' : 'GET')) '-X ${_quote(method)}',
      _quote(url),
    ].join(' '),
    for (final (name, value) in headers)
      if (name.toLowerCase() != 'accept-encoding') '-H ${_quote(value.isEmpty ? '$name;' : '$name: $value')}',
    if (compressed) '--compressed',
    if (body == null) '--data-binary @body.bin' else if (body.isNotEmpty) '--data-raw ${_quote(body)}',
  ].join(' \\\n  ');
}
