import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/request_parts.dart';

void main() {
  test('what nobody changed in an address stays as it is', () {
    const url = 'https://a.test/p?a=%7e+x&flag&b=%zz&c=1#top?x';
    final pairs = pairsOf(queryOf(url));
    expect([for (final p in pairs) (p.name, p.value)], [('a', '~ x'), ('flag', ''), ('b', '%zz'), ('c', '1')]);
    expect(withQuery(url, encodePairs(pairs)), url);
    final changed = [pairs[0], pairs[1].change(on: false), pairs[2], pairs[3].change(value: 'ä&{{v}} 2')];
    expect(withQuery(url, encodePairs(changed)), 'https://a.test/p?a=%7e+x&b=%zz&c=%C3%A4%26{{v}}+2#top?x');
    expect(withQuery(url, ''), 'https://a.test/p#top?x');
    expect(withQuery('https://a.test#t', 'a=1'), 'https://a.test?a=1#t');
    expect(changed[1].change(on: true).encoded, 'flag');
  });

  test('pairs that are off keep their place', () {
    final before = [const Pair('a', '1'), const Pair('b', '2', on: false), const Pair('c', '3')];
    String names(List<Pair> l) => l.map((p) => p.name).join();
    expect(names(keepOff(before, pairsOf('a=1&c=4'))), 'abc');
    expect(names(keepOff(before, const [])), 'b');
  });

  test('headers go to a table and back', () {
    final pairs = headerPairs('A: 1\r\n\nb:x: y\nnonsense');
    expect([for (final p in pairs) (p.name, p.value)], [('A', '1'), ('b', 'x: y'), ('nonsense', '')]);
    expect(headerLines(setHeader(pairs, 'B', '2')), 'A: 1\nb: 2\nnonsense: ');
    expect(headerLines(setHeader(setHeader(pairs, 'a', null), 'C', '3')), 'b: x: y\nnonsense: \nC: 3');
  });

  test('an Authorization header is read and written', () {
    expect(authOf(''), (AuthKind.none, '', ''));
    expect(authOf('Bearer {{t}}'), (AuthKind.bearer, '{{t}}', ''));
    expect(authOf(basicAuth('Ada', 'p:ä ')), (AuthKind.basic, 'Ada', 'p:ä '));
    expect(authOf(basicAuth('{{my user}}', '{{pw}}')), (AuthKind.basic, '{{my user}}', '{{pw}}'));
    expect(authOf('Digest x').$1, AuthKind.other);
    expect(authOf('Basic {{both}}').$1, AuthKind.other);
    expect(
      encodeBasic('A: 1\nauthorization: Basic Ada pass word\nB: 2'),
      'A: 1\nauthorization: Basic QWRhOnBhc3Mgd29yZA==\nB: 2',
    );
    expect(encodeBasic('Authorization: Basic QWRhOng='), 'Authorization: Basic QWRhOng=');
  });
}
