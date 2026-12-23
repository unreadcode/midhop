import 'dart:convert';
import 'dart:io' show HttpDate, HttpException, InternetAddress;

import 'format.dart';
import 'meaning.dart';
import 'models.dart';

enum TokenState { valid, unlimited, early, expired, expiredSince }

/// Something in the headers or the address that says who the user is.
class Token {
  Token._({this.algorithm = '', this.claims, this.user, this.password = '', this.encrypted = false});

  /// Where it was found, such as "Authorization".
  final places = <String>{};

  /// How a JSON Web Token is signed. The signature is not checked.
  final String algorithm;

  /// What a JSON Web Token says. Null if that cannot be read.
  final List<(String, String)>? claims;
  final bool encrypted;

  /// Set for a name and a password.
  final String? user;
  final String password;

  DateTime? _from, _until;

  /// Whether it was valid [at] some time, and still is [now].
  TokenState state(DateTime at, DateTime now) {
    if (_until case final until?) {
      if (!at.isBefore(until)) return TokenState.expired;
      if (_from?.isAfter(at) ?? false) return TokenState.early;
      return now.isBefore(until) ? TokenState.valid : TokenState.expiredSince;
    }
    return _from?.isAfter(at) ?? false ? TokenState.early : TokenState.unlimited;
  }
}

final _jwt = RegExp(r'(?<![\w.-])eyJ[\w-]+(?:\.[\w-]*){2,4}(?![\w.-])');
final _basic = RegExp(r'^Basic\s+([\w+/=-]+)$', caseSensitive: false);

/// Finds JSON Web Tokens, and names with passwords, in headers, cookies and
/// the address.
List<Token> findTokens(Detail d) {
  final found = <String, Token>{};
  void look(String place, String value) {
    for (final m in _jwt.allMatches(value)) {
      final text = m[0]!, token = found[text] ?? _readJwt(text);
      if (token != null) (found[text] = token).places.add(place);
    }
  }

  for (final (name, value) in [...parseHeaders(d.requestHeader), ...parseHeaders(d.responseHeader)]) {
    switch (name.toLowerCase()) {
      case '' || ':path':
        break; // the address comes below
      case 'cookie':
        for (final (cookie, value) in _pairs(value)) {
          look('Cookie $cookie', value);
        }
      case 'set-cookie':
        look('Set-Cookie ${value.split('=').first.trim()}', value);
      case 'authorization' || 'proxy-authorization' when _basic.hasMatch(value):
        if (_text(_basic.firstMatch(value)![1]!) case final text? when text.contains(':')) {
          final at = text.indexOf(':');
          final token = Token._(user: text.substring(0, at), password: text.substring(at + 1));
          (found[value] ??= token).places.add(name);
        }
      default:
        look(name, value);
    }
  }
  final query = d.url.indexOf('?');
  if (query > 0) {
    for (final part in d.url.substring(query + 1).split(RegExp('[&#]'))) {
      look('?${part.split('=').first}', part);
    }
  }
  return found.values.toList();
}

String? _text(String base64) {
  try {
    final plain = base64.replaceAll('=', '').replaceAll('+', '-').replaceAll('/', '_');
    return utf8.decode(base64Url.decode(base64Url.normalize(plain)));
  } on FormatException {
    return null;
  }
}

Token? _readJwt(String text) {
  final parts = text.split('.');
  final head = switch (_text(parts.first)) {
    final text? => Json.parse(text)?.map,
    null => null,
  };
  if (head == null || !head.containsKey('alg')) return null;
  final algorithm = _plain(head['alg']!), encrypted = parts.length == 5;
  final body = encrypted ? null : _text(parts[1]);
  final claims = body == null ? null : Json.parse(body)?.map;
  final token = Token._(
    algorithm: algorithm,
    encrypted: encrypted,
    claims: claims == null
        ? null
        : [
            for (final MapEntry(:key, :value) in claims.entries)
              (
                key,
                switch (const {'exp', 'iat', 'nbf', 'auth_time', 'updated_at'}.contains(key) ? _time(value) : null) {
                  final time? => '${formatDate(time.toLocal())}  ($value)',
                  null => _plain(value),
                },
              ),
          ],
  );
  if (claims?['nbf'] case final v?) token._from = _time(v);
  if (claims?['exp'] case final v?) token._until = _time(v);
  return token;
}

String _plain(Json v) => v.toString().startsWith('"') ? jsonDecode(v.toString()) as String : v.toString();

/// Seconds since 1970. Larger numbers are no such time, whatever was meant.
DateTime? _time(Json v) {
  final seconds = double.tryParse(v.toString());
  if (seconds == null || seconds < 0 || seconds > 1e11) return null;
  return DateTime.fromMillisecondsSinceEpoch((seconds * 1000).round(), isUtc: true);
}

/// The cookies that a request sent.
List<(String, String)> sentCookies(String header) => [
  for (final (name, value) in parseHeaders(header))
    if (name.toLowerCase() == 'cookie') ..._pairs(value),
];

Iterable<(String, String)> _pairs(String value) sync* {
  for (final part in value.split(';')) {
    if (part.trim().isNotEmpty) yield _pair(part);
  }
}

(String, String) _pair(String part) {
  final at = part.indexOf('=');
  return at < 0 ? ('', part.trim()) : (part.substring(0, at).trim(), part.substring(at + 1).trim());
}

/// Why browsers do not take a cookie.
enum CookieProblem { insecure, crossSite, prefix, domain, size }

/// A cookie that a response sets.
class SetCookie {
  SetCookie._(this.name, this.value);

  final String name, value;

  /// The host it is sent to, and whether that includes its subdomains.
  String host = '', path = '/';
  bool subdomains = false;

  /// When it ends. Null if that is when the browser is closed.
  DateTime? until;

  /// It only removes one from before.
  bool deletes = false;
  bool secure = false, httpOnly = false;
  String sameSite = '';
  CookieProblem? problem;
}

/// The cookies that the answer from [url], which came [at] some time, sets.
List<SetCookie> setCookies(String header, String url, DateTime at) => [
  for (final (name, value) in parseHeaders(header))
    if (name.toLowerCase() == 'set-cookie' && value.isNotEmpty) _readCookie(value, url, at),
];

SetCookie _readCookie(String text, String url, DateTime at) {
  final [first, ...attributes] = text.split(';');
  final (name, value) = _pair(first);
  final uri = Uri.tryParse(url), host = (uri?.host ?? '').toLowerCase();
  final c = SetCookie._(name, value)..host = host;
  final slash = uri?.path.lastIndexOf('/') ?? 0;
  final usual = slash > 0 ? uri!.path.substring(0, slash) : '/';
  c.path = usual;
  DateTime? expires;
  int? age;
  var domain = '';
  for (final (key, value) in attributes.map(_pair).map((a) => a.$1.isEmpty ? (a.$2, '') : a)) {
    switch (key.toLowerCase()) {
      case 'domain':
        domain = value.toLowerCase().replaceFirst(RegExp(r'^\.'), '');
      case 'path':
        c.path = value.startsWith('/') ? value : usual;
      case 'expires':
        expires = _date(value) ?? expires;
      case 'max-age':
        age = int.tryParse(value) ?? age;
      case 'secure':
        c.secure = true;
      case 'httponly':
        c.httpOnly = true;
      case 'samesite':
        c.sameSite = value;
    }
  }
  const longest = 100 * 365 * 86400;
  c.until = age == null ? expires : at.add(Duration(seconds: age.clamp(0, longest)));
  c.deletes = c.until != null && !c.until!.isAfter(at);
  if (domain.isNotEmpty) {
    c
      ..host = domain
      ..subdomains = InternetAddress.tryParse(domain) == null;
  }
  final safe = uri?.scheme == 'https' || uri?.scheme == 'wss';
  final local = host == 'localhost' || host.endsWith('.localhost') || host == '127.0.0.1' || host == '::1';
  final prefix = name.toLowerCase();
  c.problem = domain.isNotEmpty && host != domain && !(c.subdomains && host.endsWith('.$domain'))
      ? CookieProblem.domain
      : c.secure && !safe && !local
      ? CookieProblem.insecure
      : prefix.startsWith('__secure-') && !c.secure ||
            prefix.startsWith('__host-') && (!c.secure || domain.isNotEmpty || c.path != '/')
      ? CookieProblem.prefix
      : c.sameSite.toLowerCase() == 'none' && !c.secure
      ? CookieProblem.crossSite
      : utf8.encode(name).length + utf8.encode(value).length > 4096
      ? CookieProblem.size
      : null;
  return c;
}

DateTime? _date(String text) {
  // Many servers still write "21-Oct-2026".
  final plain = text.replaceFirstMapped(RegExp(r'^(\w{3}, \d\d)-(\w{3})-(\d{4})'), (m) => '${m[1]} ${m[2]} ${m[3]}');
  try {
    return HttpDate.parse(plain);
  } on HttpException {
    return null;
  } on FormatException {
    return null;
  }
}
