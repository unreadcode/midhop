import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/diff.dart';

void main() {
  List<String> show(String a, String b, {int effort = 1500}) => [
    for (final r in diffLines(a.split(''), b.split(''), effort: effort))
      '${r.same ? '=' : ''}${r.left == null ? '-' : a[r.left!]}${r.right == null ? '-' : b[r.right!]}',
  ];

  test('common lines stay side by side', () {
    expect(show('abc', 'abc'), ['=aa', '=bb', '=cc']);
    expect(show('abc', 'axc'), ['=aa', 'bx', '=cc']);
    expect(show('abcd', 'ad'), ['=aa', 'b-', 'c-', '=dd']);
    expect(show('', 'ab'), ['-a', '-b']);
    expect(show('abxcd', 'xef'), ['a-', 'b-', '=xx', 'ce', 'df']);
  });

  test('every line appears once and in order, whatever the texts', () {
    final random = Random(1);
    for (var round = 0; round < 500; round++) {
      String text() => [for (var i = random.nextInt(30); i > 0; i--) 'abcd'[random.nextInt(4)]].join();
      final a = text(), b = text();
      for (final effort in [1500, 3]) {
        final rows = diffLines(a.split(''), b.split(''), effort: effort);
        expect([for (final r in rows) ?r.left], [for (var i = 0; i < a.length; i++) i]);
        expect([for (final r in rows) ?r.right], [for (var i = 0; i < b.length; i++) i]);
        for (final r in rows) {
          if (r.same) expect(a[r.left!], b[r.right!]);
        }
      }
    }
  });

  test('texts without anything in common take little time', () {
    final time = Stopwatch()..start();
    final rows = diffLines([for (var i = 0; i < 50000; i++) 'a$i'], [for (var i = 0; i < 50000; i++) 'b$i']);
    expect(rows.length, 50000);
    expect(time.elapsedMilliseconds, lessThan(2000));
  });

  test('equal lines face each other even after giving up', () {
    final a = [for (var i = 0; i < 1600; i++) i.isEven ? 'a$i' : 'same$i'];
    final b = [for (var i = 0; i < 1600; i++) i.isEven ? 'b$i' : 'same$i'];
    expect(diffLines(a, b).where((r) => !r.same).length, 800);
  });

  test('the differing part of a line', () {
    expect(sharedEnds('"a": 12,', '"a": 13,'), (6, 1));
    expect(sharedEnds('aa', 'aaa'), (2, 0));
    expect(sharedEnds('😀', '😁'), (0, 0));
  });
}
