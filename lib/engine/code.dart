import 'dart:convert';

/// The languages in which a request can be written.
enum Language {
  javascript('JavaScript (fetch)'),
  python('Python (requests)'),
  go('Go'),
  php('PHP'),
  swift('Swift');

  const Language(this.title);
  final String title;
}

/// Writes a program that sends a request and prints the answer. [body] is null
/// if it is not text; the program then reads it from [file].
String toCode(
  Language language, {
  required String method,
  required String url,
  required List<(String, String)> headers,
  required String? body,
  String file = 'body.bin',
}) {
  final r = _Request(method, url, _merged(headers), body, file);
  return switch (language) {
    Language.javascript => _javascript(r),
    Language.python => _python(r),
    Language.go => _go(r),
    Language.php => _php(r),
    Language.swift => _swift(r),
  };
}

class _Request {
  _Request(this.method, this.url, this.headers, this.body, this.file);
  final String method, url, file;
  final List<(String, String)> headers;
  final String? body;

  bool get hasBody => body != '';

  /// Whether nothing says what the body is. Some languages would make it up.
  bool get untyped => hasBody && !headers.any((h) => h.$1.toLowerCase() == 'content-type');
}

/// One field for each name, because most languages keep them in a map. HTTP/2
/// splits cookies into several fields. Without an Accept-Encoding of their
/// own, all these languages ask for what they can undo.
List<(String, String)> _merged(List<(String, String)> headers) {
  final out = <String, (String, String)>{};
  for (final (name, value) in headers) {
    final key = name.toLowerCase();
    if (key == 'accept-encoding') continue;
    final before = out[key];
    out[key] = before == null ? (name, value) : (before.$1, '${before.$2}${key == 'cookie' ? '; ' : ', '}$value');
  }
  return [...out.values];
}

/// Characters that would be lost or not be allowed in a source file.
final _hidden = RegExp('[\x00-\x1f\x7f\u2028\u2029\ufeff]');

/// Puts a text into quotes. [code] writes a hidden character that has no
/// short form.
String _quoted(String s, String quote, String Function(int) code, {String also = ''}) {
  final out = StringBuffer(quote);
  for (final rune in s.runes) {
    final c = String.fromCharCode(rune);
    out.write(switch (c) {
      '\n' => r'\n',
      '\r' => r'\r',
      '\t' => r'\t',
      _ when c == quote || c == r'\' || also.contains(c) => '\\$c',
      _ when _hidden.hasMatch(c) => code(rune),
      _ => c,
    });
  }
  return '$out$quote';
}

String _hex(int rune, int digits) => rune.toRadixString(16).padLeft(digits, '0');

/// Single quotes, unless that would need more backslashes.
String _script(String s) => _quoted(
  s,
  s.contains("'") && !s.contains('"') ? '"' : "'",
  (c) => c < 256 ? '\\x${_hex(c, 2)}' : '\\u${_hex(c, 4)}',
);

String _javascript(_Request r) {
  // Values of fields are bytes there, one for each character.
  String bytes(String s) => _script(
    latin1.decode(utf8.encode(s)),
  ).replaceAllMapped(RegExp('[\x80-\xff]'), (m) => '\\x${_hex(m[0]!.codeUnitAt(0), 2)}');
  final bare = r.hasBody && (r.method == 'GET' || r.method == 'HEAD');
  final options = [
    if (r.method != 'GET') '  method: ${_script(r.method)},',
    if (r.headers.isNotEmpty) ...[
      '  headers: {',
      for (final (name, value) in r.headers) '    ${_script(name)}: ${bytes(value)},',
      '  },',
    ],
    if (r.hasBody && !bare)
      '  body: ${switch (r.body) {
        null => 'await readFile(${_script(r.file)})',
        final text when r.untyped => 'new TextEncoder().encode(${_script(text)})',
        final text => _script(text),
      }},',
  ];
  return [
    if (r.body == null && !bare) ...["import { readFile } from 'node:fs/promises';", ''],
    if (bare) '// The original has a body, which fetch does not send with ${r.method}.',
    if (options.isEmpty)
      'const response = await fetch(${_script(r.url)});'
    else ...[
      'const response = await fetch(${_script(r.url)}, {',
      ...options,
      '});',
    ],
    'console.log(response.status, await response.text());',
    '',
  ].join('\n');
}

String _python(_Request r) {
  // Other text would be sent as Latin-1.
  String value(String s) => s.runes.every((c) => c < 128) ? _script(s) : '${_script(s)}.encode()';
  const short = {'GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'};
  final known = short.contains(r.method);
  return [
    'import requests',
    '',
    'response = requests.${known ? r.method.toLowerCase() : 'request'}(',
    if (!known) '    ${_script(r.method)},',
    '    ${_script(r.url)},',
    if (r.headers.isNotEmpty) ...[
      '    headers={',
      for (final (name, v) in r.headers) '        ${_script(name)}: ${value(v)},',
      '    },',
    ],
    if (r.body == null) "    data=open(${_script(r.file)}, 'rb')," else if (r.hasBody) '    data=${value(r.body!)},',
    ')',
    'print(response.status_code, response.text)',
    '',
  ].join('\n');
}

String _go(_Request r) {
  String text(String s) {
    // Backquotes keep everything as it is, but cannot hold everything.
    final plain = !s.contains('`') && !s.replaceAll('\n', '').contains(_hidden);
    return plain && s.contains(RegExp(r'["\\]'))
        ? '`$s`'
        : _quoted(s, '"', (c) => c < 256 ? '\\x${_hex(c, 2)}' : '\\u${_hex(c, 4)}');
  }

  return [
    'package main',
    '',
    'import (',
    '\t"fmt"',
    '\t"io"',
    '\t"net/http"',
    if (r.body == null) '\t"os"' else if (r.hasBody) '\t"strings"',
    ')',
    '',
    'func main() {',
    if (r.body == null) ...[
      '\tbody, err := os.Open(${text(r.file)})',
      '\tif err != nil {',
      '\t\tpanic(err)',
      '\t}',
    ] else if (r.hasBody)
      '\tbody := strings.NewReader(${text(r.body!)})',
    '\treq, err := http.NewRequest(${text(r.method)}, ${text(r.url)}, ${r.hasBody ? 'body' : 'nil'})',
    '\tif err != nil {',
    '\t\tpanic(err)',
    '\t}',
    for (final (name, value) in r.headers)
      if (name.toLowerCase() == 'host')
        '\treq.Host = ${text(value)}'
      else
        '\treq.Header.Set(${text(name)}, ${text(value)})',
    '\tresp, err := http.DefaultClient.Do(req)',
    '\tif err != nil {',
    '\t\tpanic(err)',
    '\t}',
    '\tdefer resp.Body.Close()',
    '\tdata, err := io.ReadAll(resp.Body)',
    '\tif err != nil {',
    '\t\tpanic(err)',
    '\t}',
    '\tfmt.Println(resp.StatusCode, string(data))',
    '}',
    '',
  ].join('\n');
}

String _php(_Request r) {
  String text(String s) => s.contains(_hidden)
      ? _quoted(s, '"', (c) => '\\u{${_hex(c, 1)}}', also: r'$')
      : "'${s.replaceAll(r'\', r'\\').replaceAll("'", r"\'")}'";
  return [
    '<?php',
    '',
    r'$curl = curl_init('
        '${text(r.url)});',
    if (r.hasBody && r.method == 'HEAD') '// The original has a body, which is not sent with HEAD.',
    r'curl_setopt_array($curl, [',
    if (r.method == 'HEAD')
      '    CURLOPT_NOBODY => true,'
    else if (r.method != 'GET' || r.hasBody)
      '    CURLOPT_CUSTOMREQUEST => ${text(r.method)},',
    if (r.headers.isNotEmpty || r.untyped) ...[
      '    CURLOPT_HTTPHEADER => [',
      if (r.untyped) "        'Content-Type:',",
      for (final (name, value) in r.headers) '        ${text(value.isEmpty ? '$name;' : '$name: $value')},',
      '    ],',
    ],
    if (r.body == null)
      '    CURLOPT_POSTFIELDS => file_get_contents(${text(r.file)}),'
    else if (r.hasBody)
      '    CURLOPT_POSTFIELDS => ${text(r.body!)},',
    "    CURLOPT_ENCODING => '',",
    '    CURLOPT_RETURNTRANSFER => true,',
    ']);',
    r'$body = curl_exec($curl);',
    r'if ($body === false) {',
    r'    exit(curl_error($curl));',
    '}',
    r"echo curl_getinfo($curl, CURLINFO_RESPONSE_CODE), ' ', $body, PHP_EOL;",
    '',
  ].join('\n');
}

String _swift(_Request r) {
  final bare = r.hasBody && const {'GET', 'HEAD'}.contains(r.method);
  String text(String s) => s.contains(RegExp(r'["\\]')) && !s.contains('#') && !s.contains(_hidden)
      ? '#"$s"#'
      : _quoted(s, '"', (c) => '\\u{${_hex(c, 1)}}');
  return [
    'import Foundation',
    '',
    'var request = URLRequest(url: URL(string: ${text(r.url)})!)',
    if (r.method != 'GET') 'request.httpMethod = ${text(r.method)}',
    for (final (name, value) in r.headers) 'request.setValue(${text(value)}, forHTTPHeaderField: ${text(name)})',
    if (r.untyped && !bare) ...[
      '// The original has no type. URLSession would say that it is a form.',
      'request.setValue("", forHTTPHeaderField: "Content-Type")',
    ],
    if (bare)
      '// The original has a body, which URLSession does not send with ${r.method}.'
    else if (r.body == null)
      'request.httpBody = try Data(contentsOf: URL(fileURLWithPath: ${text(r.file)}))'
    else if (r.hasBody)
      'request.httpBody = Data(${text(r.body!)}.utf8)',
    '',
    'let (data, response) = try await URLSession.shared.data(for: request)',
    'print((response as! HTTPURLResponse).statusCode, String(decoding: data, as: UTF8.self))',
    '',
  ].join('\n');
}
