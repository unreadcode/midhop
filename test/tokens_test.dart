import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/tokens.dart';

String jwt(String head, String body, [String rest = 'c2ln']) {
  String part(String s) => base64Url.encode(utf8.encode(s)).replaceAll('=', '');
  return '${part(head)}.${part(body)}.$rest';
}

void main() {
  Detail detail({String url = 'https://a.test/x', String request = '', String response = ''}) => Detail.fromJson({
    'id': 1,
    'kind': 'http',
    'url': url,
    'req_header': request,
    'resp_header': response,
    'done': true,
    'duration_us': 0,
    'req': {'size': 0, 'stored': 0},
    'resp': {'size': 0, 'stored': 0},
  });
  final at = DateTime.utc(2026, 12, 23, 12);
  int seconds(Duration d) => at.add(d).millisecondsSinceEpoch ~/ 1000;

  test('a token tells what it says, with long numbers as they are', () {
    final token = jwt(
      '{"alg":"RS256","typ":"JWT"}',
      '{"sub":"李雷","id":12345678901234567890,"roles":["a","b"],"exp":1}',
    );
    final all = findTokens(
      detail(
        url: 'https://a.test/x?access_token=$token&b=1',
        request:
            'GET /x?access_token=$token HTTP/1.1\r\nAuthorization: Bearer $token\r\nCookie: a=b; session=$token\r\n',
        response: 'HTTP/1.1 200 OK\r\nSet-Cookie: next=$token; Path=/\r\n',
      ),
    );
    expect(all.single.places, ['Authorization', 'Cookie session', 'Set-Cookie next', '?access_token']);
    expect(all.single.algorithm, 'RS256');
    final claims = Map.fromEntries(all.single.claims!.map((c) => MapEntry(c.$1, c.$2)));
    expect(claims['sub'], '李雷');
    expect(claims['id'], '12345678901234567890');
    expect(claims['roles'], '["a", "b"]');
    expect(claims['exp'], matches(r'^\d{4}-\d\d-\d\d \d\d:\d\d:\d\d  \(1\)$'));
  });

  test('a token is valid from and until its times', () {
    TokenState state(String body, {Duration later = Duration.zero}) =>
        findTokens(detail(request: 'X-Token: ${jwt('{"alg":"none"}', body, '')}')).single.state(at, at.add(later));
    const hour = Duration(hours: 1), day = Duration(days: 1);
    expect(state('{"exp":${seconds(hour)}}'), TokenState.valid);
    expect(state('{"exp":${seconds(hour)}}', later: day), TokenState.expiredSince);
    expect(state('{"exp":${seconds(-hour)}}'), TokenState.expired);
    expect(state('{"exp":${seconds(Duration.zero)}}'), TokenState.expired);
    expect(state('{"exp":${seconds(day)},"nbf":${seconds(hour)}}'), TokenState.early);
    expect(state('{"nbf":${seconds(hour)}}'), TokenState.early);
    expect(state('{}'), TokenState.unlimited);
    // Milliseconds are no valid time, so nothing is claimed about them.
    expect(state('{"exp":${seconds(hour)}000}'), TokenState.unlimited);
  });

  test('what only looks like a token is left alone', () {
    for (final value in ['eyJhbGciOi.x.y', 'eyJ.eyJ.', 'a.b.c', 'eyJhIjoxfQ.e30.x', 'Basic !!!', 'Basic YQ==']) {
      expect(findTokens(detail(request: 'Authorization: $value')), isEmpty, reason: value);
    }
    final sealed = findTokens(
      detail(request: 'Authorization: Bearer ${jwt('{"alg":"dir","enc":"A256GCM"}', '', 'a.b.c')}'),
    );
    expect((sealed.single.encrypted, sealed.single.claims), (true, null));
  });

  test('a name and a password', () {
    final basic = base64.encode(utf8.encode('ada:pass:wörd?>'));
    final token = findTokens(detail(request: 'authorization: basic $basic')).single;
    expect((token.user, token.password), ('ada', 'pass:wörd?>'));
  });

  test('cookies that are sent', () {
    expect(sentCookies(':method: GET\r\ncookie: a=1\r\ncookie: b=x=y; c\r\n'), [('a', '1'), ('b', 'x=y'), ('', 'c')]);
  });

  SetCookie set(String text, [String url = 'https://www.a.test/v1/login']) =>
      setCookies('Set-Cookie: $text\r\n', url, at).single;

  test('a cookie tells where and how long it goes', () {
    var c = set('id=1; Domain=.a.test; Path=/; Max-Age=60; Expires=Wed, 21 Oct 2015 07:28:00 GMT; httponly; Secure');
    expect((c.name, c.value, c.host, c.subdomains, c.path), ('id', '1', 'a.test', true, '/'));
    expect((c.until, c.deletes, c.httpOnly, c.secure), (at.add(const Duration(minutes: 1)), false, true, true));
    c = set('id=1');
    expect((c.host, c.subdomains, c.path, c.until, c.deletes), ('www.a.test', false, '/v1', null, false));
    for (final gone in ['Max-Age=0', 'Max-Age=-1', 'Expires=Thu, 01 Jan 1970 00:00:00 GMT']) {
      expect(set('id=; $gone').deletes, isTrue, reason: gone);
    }
    for (final date in ['Wed, 21 Oct 2037 07:28:00 GMT', 'Wed, 21-Oct-2037 07:28:00 GMT']) {
      expect(set('id=1; Expires=$date').until, DateTime.utc(2037, 10, 21, 7, 28), reason: date);
    }
    expect(set('id=1; Expires=soon; Max-Age=99999999999999').deletes, isFalse);
  });

  test('a cookie that browsers do not take', () {
    for (final (text, url, problem) in [
      ('a=1; Secure', 'http://a.test/', CookieProblem.insecure),
      ('a=1; Secure', 'http://localhost:3000/', null),
      ('a=1; SameSite=None', 'https://a.test/', CookieProblem.crossSite),
      ('a=1; SameSite=None; Secure', 'https://a.test/', null),
      ('a=1; Domain=b.test', 'https://a.test/', CookieProblem.domain),
      ('a=1; Domain=a.test', 'https://not-a.test/', CookieProblem.domain),
      ('a=1; Domain=www.a.test', 'https://a.test/', CookieProblem.domain),
      ('a=1; Domain=127.0.0.1', 'http://127.0.0.1/', null),
      ('__Host-a=1; Secure; Path=/', 'https://a.test/x/y', null),
      ('__Host-a=1; Secure', 'https://a.test/x/y', CookieProblem.prefix),
      ('__Secure-a=1', 'https://a.test/', CookieProblem.prefix),
      ('a=${'x' * 4096}', 'https://a.test/', CookieProblem.size),
    ]) {
      expect(set(text, url).problem, problem, reason: '$text from $url');
    }
  });
}
