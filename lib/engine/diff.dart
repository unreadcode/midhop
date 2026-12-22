import 'dart:math';
import 'dart:typed_data';

/// One line of a comparison. A side without a counterpart is null.
class DiffRow {
  const DiffRow(this.left, this.right, {this.same = false});

  /// Line numbers, from 0.
  final int? left, right;
  final bool same;
}

/// Compares two texts line by line, after Myers. Past [effort] differences it
/// stops looking for lines that stayed the same, which bounds the time and the
/// memory for texts that have nothing in common.
List<DiffRow> diffLines(List<String> a, List<String> b, {int effort = 1500}) {
  var start = 0, endA = a.length, endB = b.length;
  while (start < endA && start < endB && a[start] == b[start]) {
    start++;
  }
  while (endA > start && endB > start && a[endA - 1] == b[endB - 1]) {
    endA--;
    endB--;
  }
  final rows = [for (var i = 0; i < start; i++) DiffRow(i, i, same: true)];
  // What changed between two common lines stands side by side.
  var x = start, y = start;
  void change(int toX, int toY) {
    for (; x < toX || y < toY; x++, y++) {
      // Where the search gave up, equal lines may still face each other.
      final same = x < toX && y < toY && a[x] == b[y];
      rows.add(DiffRow(x < toX ? x : null, y < toY ? y : null, same: same));
    }
    x = toX;
    y = toY;
  }

  for (final (cx, cy) in _common(a, b, start, endA, endB, effort)) {
    change(cx, cy);
    rows.add(DiffRow(x++, y++, same: true));
  }
  change(endA, endB);
  for (; endA < a.length; endA++, endB++) {
    rows.add(DiffRow(endA, endB, same: true));
  }
  return rows;
}

/// The lines that both have in common, between [start] and the two ends.
List<(int, int)> _common(List<String> a, List<String> b, int start, int endA, int endB, int effort) {
  final n = endA - start, m = endB - start;
  if (n == 0 || m == 0) return const [];
  final most = min(n + m, effort), v = Int32List(2 * most + 3), mid = most + 1;
  final trace = <Int32List>[];
  for (var d = 0; d <= most; d++) {
    // Only the part that this round can read is kept.
    trace.add(Int32List.sublistView(v, mid - d - 1, mid + d + 2).sublist(0));
    for (var k = -d; k <= d; k += 2) {
      var x = k == -d || k != d && v[mid + k - 1] < v[mid + k + 1] ? v[mid + k + 1] : v[mid + k - 1] + 1;
      var y = x - k;
      while (x < n && y < m && a[start + x] == b[start + y]) {
        x++;
        y++;
      }
      v[mid + k] = x;
      if (x >= n && y >= m) return _walk(trace, n, m, start);
    }
  }
  return const [];
}

List<(int, int)> _walk(List<Int32List> trace, int n, int m, int start) {
  final out = <(int, int)>[];
  var x = n, y = m;
  for (var d = trace.length - 1; d >= 0; d--) {
    final v = trace[d], mid = d + 1, k = x - y;
    final before = k == -d || k != d && v[mid + k - 1] < v[mid + k + 1] ? k + 1 : k - 1;
    final fromX = d == 0 ? 0 : v[mid + before], fromY = d == 0 ? 0 : fromX - before;
    while (x > fromX && y > fromY) {
      x--;
      y--;
      out.add((start + x, start + y));
    }
    x = fromX;
    y = fromY;
  }
  return out.reversed.toList();
}

/// Where two lines differ: the length of what they share at the start and at
/// the end.
(int, int) sharedEnds(String a, String b) {
  final most = min(a.length, b.length);
  var head = 0, tail = 0;
  while (head < most && a.codeUnitAt(head) == b.codeUnitAt(head)) {
    head++;
  }
  // Never cut a character in two.
  if (head > 0 && head < a.length && (a.codeUnitAt(head - 1) & 0xfc00) == 0xd800) head--;
  while (tail < most - head && a.codeUnitAt(a.length - 1 - tail) == b.codeUnitAt(b.length - 1 - tail)) {
    tail++;
  }
  if (tail > 0 && (a.codeUnitAt(a.length - tail) & 0xfc00) == 0xdc00) tail--;
  return (head, tail);
}
