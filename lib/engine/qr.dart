import 'dart:convert';
import 'dart:typed_data';

/// The longest text that [qrCode] takes, in bytes. An address needs 30.
const qrMost = 42;

/// A QR code of 29 by 29 (version 3, error correction M), row by row; true is
/// dark. It always has the same size and mask, which every reader takes and
/// which is enough for an address.
List<List<bool>> qrCode(String text) {
  final bytes = utf8.encode(text);
  if (bytes.length > qrMost) throw ArgumentError.value(text, 'text', 'too long');
  const size = 29, room = 44, checks = 26;

  // The text in bytes, after its kind and length, then padding.
  final bits = <bool>[];
  void add(int value, int count) {
    for (var i = count - 1; i >= 0; i--) {
      bits.add(value >> i & 1 == 1);
    }
  }

  add(4, 4);
  add(bytes.length, 8);
  for (final b in bytes) {
    add(b, 8);
  }
  add(0, 4);
  for (var pad = 0xec; bits.length < room * 8; pad ^= 0xec ^ 0x11) {
    add(pad, 8);
  }
  final data = Uint8List(room);
  for (var i = 0; i < bits.length; i++) {
    if (bits[i]) data[i >> 3] |= 0x80 >> (i & 7);
  }
  for (final b in _remainder(data, checks)) {
    add(b, 8);
  }

  final dark = List.generate(size, (_) => List.filled(size, false));
  final taken = List.generate(size, (_) => List.filled(size, false));
  void set(int row, int column, bool on) {
    if (row < 0 || column < 0 || row >= size || column >= size) return;
    dark[row][column] = on;
    taken[row][column] = true;
  }

  // Squares around a centre, each ring in one colour.
  void rings(int row, int column, int reach, bool Function(int ring) on) {
    for (var r = -reach; r <= reach; r++) {
      for (var c = -reach; c <= reach; c++) {
        set(row + r, column + c, on(r.abs() > c.abs() ? r.abs() : c.abs()));
      }
    }
  }

  for (var i = 0; i < size; i++) {
    set(6, i, i.isEven);
    set(i, 6, i.isEven);
  }
  for (final (row, column) in const [(3, 3), (3, size - 4), (size - 4, 3)]) {
    rings(row, column, 4, (ring) => ring != 2 && ring != 4);
  }
  rings(22, 22, 2, (ring) => ring != 1);

  // Correction M is 0 and so is the mask, which leaves only the fixed pattern.
  const format = 0x5412;
  bool f(int i) => format >> i & 1 == 1;
  for (var i = 0; i < 15; i++) {
    // Down along the left finder and up along its bottom, then once more.
    final (row, column) = i < 6
        ? (i, 8)
        : i < 8
        ? (i + 1, 8)
        : i == 8
        ? (8, 7)
        : (8, 14 - i);
    set(row, column, f(i));
    i < 8 ? set(8, size - 1 - i, f(i)) : set(size - 15 + i, 8, f(i));
  }
  set(size - 8, 8, true);

  // In pairs of columns from the right, up and down in turn.
  var next = 0, up = true;
  for (var right = size - 1; right > 0; right -= 2) {
    if (right == 6) right--;
    for (var i = 0; i < size; i++) {
      final row = up ? size - 1 - i : i;
      for (final column in [right, right - 1]) {
        if (taken[row][column]) continue;
        final on = next < bits.length && bits[next];
        next++;
        dark[row][column] = on != (row + column).isEven;
      }
    }
    up = !up;
  }
  return dark;
}

/// The Reed-Solomon check bytes of [data].
Uint8List _remainder(Uint8List data, int count) {
  int times(int a, int b) {
    var out = 0;
    for (var i = 7; i >= 0; i--) {
      out = out << 1 ^ (out >> 7) * 0x11d;
      if (b >> i & 1 == 1) out ^= a;
    }
    return out;
  }

  final divisor = Uint8List(count)..[count - 1] = 1;
  for (var i = 0, root = 1; i < count; i++, root = times(root, 2)) {
    for (var j = 0; j < count; j++) {
      divisor[j] = times(divisor[j], root) ^ (j + 1 < count ? divisor[j + 1] : 0);
    }
  }
  final out = Uint8List(count);
  for (final b in data) {
    final factor = b ^ out[0];
    out.setRange(0, count - 1, out, 1);
    out[count - 1] = 0;
    for (var j = 0; j < count; j++) {
      out[j] ^= times(divisor[j], factor);
    }
  }
  return out;
}
