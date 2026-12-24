import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'json_path.dart';

/// A column of a [JsonTable]: a field of the elements. A name that an object
/// repeats has a column for each time.
class JsonColumn {
  JsonColumn._(this._raw) : name = jsonDecode(_raw) as String, whole = false;
  JsonColumn._whole() : name = r'$', _raw = '', whole = true;

  final String name, _raw;

  /// Whether it holds the elements that are not objects.
  final bool whole;

  /// The name as it can be shown on one line.
  late final String title = whole ? name : _readable(_raw);
}

/// Where a value is in the text, and how many values are in it, or -1 if it is
/// neither an object nor a list.
typedef JsonCell = (int from, int to, int count);

/// A list of objects in JSON as rows and columns. It holds places in the text
/// only, so that values stay as they are written and a long list stays cheap.
class JsonTable {
  JsonTable._(this.text, this._steps, this.columns, this._rows, this._firsts, this._cells);

  /// [json] must come from `indentJson`. Returns null unless it is a list with
  /// mostly objects, or has exactly one such list within its objects.
  static JsonTable? read(String json) {
    if (json.isEmpty) return null;
    final reader = _Reader(json)..look(const [], 0);
    return reader.found.length == 1 ? reader.found.single : null;
  }

  /// Fields that hardly any two elements share make no table.
  static const _mostCells = 20000000;

  final String text;
  final List<String> _steps;
  final List<JsonColumn> columns;

  /// The start and the end of each element.
  final Int32List _rows;

  /// The first of its cells, and behind the last row the number of all.
  final Int32List _firsts;

  /// Column, start, end and count of each cell.
  final Int32List _cells;

  int get length => _rows.length ~/ 2;

  /// The path to the list, or `$` if it is all there is.
  String get path => pathOf(_steps);

  /// Where the element starts in the text.
  int start(int row) => _rows[2 * row];

  /// Null if the element does not have it.
  JsonCell? cell(int row, int column) {
    if (columns[column].whole) {
      final from = _rows[2 * row], to = _rows[2 * row + 1];
      return text.codeUnitAt(from) == _object ? null : (from, to, (_Reader(text)..i = from).skip());
    }
    final first = _firsts[row], end = _firsts[row + 1];
    // Most elements have the same fields in the same order.
    final guess = first + column;
    if (guess < end && _cells[4 * guess] == column) return _cellAt(guess);
    for (var i = first; i < end; i++) {
      if (_cells[4 * i] == column) return _cellAt(i);
    }
    return null;
  }

  JsonCell _cellAt(int i) => (_cells[4 * i + 1], _cells[4 * i + 2], _cells[4 * i + 3]);

  /// The value on one line: a string without its quotes, unless it would look
  /// like another value without them, and only the size of an object or a list.
  String shown(JsonCell cell) {
    final (from, to, count) = cell;
    if (count >= 0) {
      final size = count == 0 ? '' : '$count';
      return text.codeUnitAt(from) == _object ? '{$size}' : '[$size]';
    }
    if (text.codeUnitAt(from) != _quote) return _cut(text.substring(from, min(to, from + 301)), 300);
    final end = _head(from, to, 300);
    final raw = end == to ? text.substring(from, to) : '${text.substring(from, end)}"';
    final plain = _readable(raw);
    return '${_ambiguous.hasMatch(plain) ? raw : plain}${end == to ? '' : '…'}';
  }

  /// More of the value, for a tooltip.
  String detail(JsonCell cell) {
    final (from, to, count) = cell;
    if (count < 0 && text.codeUnitAt(from) == _quote) {
      final end = _head(from, to, 1000);
      final raw = end == to ? text.substring(from, to) : '${text.substring(from, end)}"';
      final plain = jsonDecode(raw) as String;
      return _lines('${_alone.hasMatch(plain) ? raw : plain}${end == to ? '' : '…'}');
    }
    return _lines(_cut(_value(from, min(to, from + 5000)), 1000));
  }

  static String _lines(String s) {
    final lines = s.split('\n');
    return lines.length <= 25 ? s : '${lines.take(25).join('\n')}\n…';
  }

  /// The end of a string or of its first [most] characters, but not within one.
  int _head(int from, int to, int most) {
    var i = from + 1;
    while (i < to - 1) {
      if (i - from > most) return i;
      final c = text.codeUnitAt(i);
      if (c == 0x5c) {
        if (text.codeUnitAt(i + 1) != 0x75) {
          i += 2;
        } else {
          final high = '89abAB'.contains(text[i + 3]) && 'dD'.contains(text[i + 2]);
          i += high && text.startsWith(r'\u', i + 6) ? 12 : 6;
        }
      } else {
        i += c & 0xfc00 == 0xd800 ? 2 : 1;
      }
    }
    return to;
  }

  /// As it is written, without the indentation around it.
  String valueOf(JsonCell cell) => _value(cell.$1, cell.$2);
  String rowText(int row) => _value(_rows[2 * row], _rows[2 * row + 1]);

  String _value(int from, int to) {
    var line = from;
    while (line > 0 && text.codeUnitAt(line - 1) != 0x0a) {
      line--;
    }
    var indent = 0;
    while (text.codeUnitAt(line + indent) == 0x20) {
      indent++;
    }
    return text.substring(from, to).replaceAll('\n${' ' * indent}', '\n');
  }

  /// The rows ordered by a column: numbers by value, then texts, then all else.
  /// Rows without a value stay last in both directions.
  Int32List sorted(int column, {bool down = false}) {
    final n = length, ranks = Uint8List(n), numbers = Float64List(n), texts = List.filled(n, '');
    for (var row = 0; row < n; row++) {
      final at = cell(row, column);
      if (at == null) {
        ranks[row] = 5;
        continue;
      }
      final (from, to, count) = at;
      if (count >= 0) {
        ranks[row] = 3;
        numbers[row] = count.toDouble();
        continue;
      }
      final raw = texts[row] = text.substring(from, to);
      switch (raw.codeUnitAt(0)) {
        case _quote:
          ranks[row] = 1;
          texts[row] = (jsonDecode(raw) as String).toLowerCase();
        case 0x74 || 0x66: // true or false
          ranks[row] = 2;
        case 0x6e: // null
          ranks[row] = 4;
        default:
          numbers[row] = double.parse(raw);
      }
    }
    int compare(int a, int b) {
      final rank = ranks[a];
      if (rank != ranks[b]) {
        final last = rank > 3 || ranks[b] > 3;
        return down && !last ? ranks[b] - rank : rank - ranks[b];
      }
      final x = numbers[a], y = numbers[b];
      final by = rank > 3
          ? 0
          : x != y
          ? (x < y ? -1 : 1)
          : rank == 0
          ? compareNumbers(texts[a], texts[b])
          : texts[a].compareTo(texts[b]);
      return by == 0
          ? a - b
          : down
          ? -by
          : by;
    }

    return Int32List.fromList(List.generate(n, (i) => i)..sort(compare));
  }

  /// All of it by RFC 4180, with the rows in [order]. An object or a list is on
  /// one line, and an empty string has quotes, unlike a field that is missing.
  String csv([Int32List? order]) {
    final out = StringBuffer(columns.map((c) => _csvText(c.name)).join(','))..write('\r\n');
    for (var i = 0; i < length; i++) {
      final row = order?[i] ?? i;
      for (var column = 0; column < columns.length; column++) {
        if (column > 0) out.write(',');
        if (cell(row, column) case (final from, final to, final count)?) {
          final raw = text.substring(from, to);
          out.write(
            count >= 0
                ? _csvField(_compact(raw))
                : raw.codeUnitAt(0) == _quote
                ? _csvText(jsonDecode(raw) as String)
                : raw,
          );
        } else if (columns.length == 1) {
          out.write('""'); // an empty line would be no row
        }
      }
      out.write('\r\n');
    }
    return out.toString();
  }
}

const _quote = 0x22, _object = 0x7b, _list = 0x5b;

bool _blank(int c) => c == 0x20 || c == 0x0a || c == 0x0d || c == 0x09;

/// Reads JSON that is known to be valid.
class _Reader {
  _Reader(this.s);

  final String s;
  int i = 0;
  final found = <JsonTable>[];

  /// Lists further down are still within reach by a path.
  static const _deepest = 16;

  void _space() {
    while (i < s.length && _blank(s.codeUnitAt(i))) {
      i++;
    }
  }

  String _string() {
    final from = i;
    _skipString();
    return s.substring(from, i);
  }

  void _skipString() {
    for (i++; ; i++) {
      final c = s.codeUnitAt(i);
      if (c == 0x5c) {
        i++;
      } else if (c == _quote) {
        break;
      }
    }
    i++;
  }

  /// Goes behind a value, and returns how many are in it, or -1.
  int skip() {
    final first = s.codeUnitAt(i);
    if (first == _quote) {
      _skipString();
      return -1;
    }
    if (first != _object && first != _list) {
      while (i < s.length) {
        final c = s.codeUnitAt(i);
        if (c == 0x2c || c == 0x5d || c == 0x7d || _blank(c)) break;
        i++;
      }
      return -1;
    }
    var depth = 0, commas = 0, empty = true;
    do {
      final c = s.codeUnitAt(i);
      if (c == _quote) {
        empty = false;
        _skipString();
        continue;
      }
      if (c == _object || c == _list) {
        if (depth++ > 0) empty = false;
      } else if (c == 0x5d || c == 0x7d) {
        depth--;
      } else if (c == 0x2c) {
        if (depth == 1) commas++;
      } else if (!_blank(c)) {
        empty = false;
      }
      i++;
    } while (depth > 0);
    return empty ? 0 : commas + 1;
  }

  /// Goes through the fields of an object, each of which [value] has to read.
  void _fields(void Function(int key) value) {
    i++;
    _space();
    while (s.codeUnitAt(i) != 0x7d) {
      final key = i;
      value(key);
      _space();
      if (s.codeUnitAt(i) == 0x2c) i++;
      _space();
    }
    i++;
  }

  void _colon() {
    _space();
    i++;
    _space();
  }

  void look(List<String> steps, int depth) {
    _space();
    final c = s.codeUnitAt(i);
    if (c == _list) {
      if (_table(steps) case final table?) found.add(table);
    } else if (c == _object && depth < _deepest) {
      _fields((_) {
        final name = jsonDecode(_string()) as String;
        _colon();
        found.length < 2 ? look([...steps, name], depth + 1) : skip();
      });
    } else {
      skip();
    }
  }

  JsonTable? _table(List<String> steps) {
    final rows = _Ints(), firsts = _Ints(), cells = _Ints();
    final columns = <JsonColumn>[], names = <String, _Name>{}, owners = <_Name?>[];
    var objects = 0;
    i++;
    _space();
    while (s.codeUnitAt(i) != 0x5d) {
      final row = rows.length ~/ 2;
      rows.add(i);
      firsts.add(cells.length ~/ 4);
      if (s.codeUnitAt(i) == _object) {
        objects++;
        var next = 0;
        _fields((key) {
          var column = -1;
          // Mostly it is the field that came next in the elements before.
          if (next < columns.length) {
            final raw = columns[next]._raw, owner = owners[next];
            if (owner != null && owner.row != row && s.startsWith(raw, key)) {
              column = next;
              i += raw.length;
              owner
                ..row = row
                ..used = 1;
            }
          }
          if (column < 0) {
            final raw = _string();
            final name = names.putIfAbsent(jsonDecode(raw) as String, _Name.new);
            if (name.row != row) {
              name
                ..row = row
                ..used = 0;
            }
            if (name.used == name.columns.length) {
              name.columns.add(columns.length);
              owners.add(name.used == 0 ? name : null);
              columns.add(JsonColumn._(raw));
            }
            column = name.columns[name.used++];
          }
          next = column + 1;
          _colon();
          final from = i, count = skip();
          cells
            ..add(column)
            ..add(from)
            ..add(i)
            ..add(count);
        });
      } else {
        skip();
      }
      rows.add(i);
      _space();
      if (s.codeUnitAt(i) == 0x2c) i++;
      _space();
    }
    i++;
    final length = rows.length ~/ 2;
    if (objects * 2 <= length || columns.isEmpty) return null;
    if (objects < length) columns.add(JsonColumn._whole());
    if (length * columns.length > JsonTable._mostCells) return null;
    firsts.add(cells.length ~/ 4);
    return JsonTable._(s, steps, columns, rows.done(), firsts.done(), cells.done());
  }
}

/// The columns of a name, and how many of them the current row has filled.
class _Name {
  final columns = <int>[];
  int row = -1, used = 0;
}

/// A list of numbers that grows without an object for each.
class _Ints {
  var _data = Int32List(64);
  int length = 0;

  void add(int n) {
    if (length == _data.length) _data = Int32List(2 * length)..setAll(0, _data);
    _data[length++] = n;
  }

  Int32List done() => Int32List.fromList(Int32List.sublistView(_data, 0, length));
}

final _control = RegExp('[\u0000-\u001f\u007f\u2028\u2029]');

/// Half of a character, which JSON can hold but no text can show.
final _alone = RegExp(r'\p{Cs}', unicode: true);

/// What without quotes looks like another value, or like none.
final _ambiguous = RegExp(r'^(?:-?\d[\d.eE+-]*|true|false|null|\{\d*\}|\[\d*\]|\s.*|.*\s)$');

/// A string without quotes and escapes if it is fit to be shown on one line.
String _readable(String raw) {
  final s = jsonDecode(raw) as String;
  return s.isEmpty || _control.hasMatch(s) || _alone.hasMatch(s) ? raw : s;
}

String _cut(String s, int most) {
  if (s.length <= most) return s;
  if (s.codeUnitAt(most - 1) & 0xfc00 == 0xd800) most--;
  return '${s.substring(0, most)}…';
}

final _number = RegExp(r'^(-?)(\d+)(?:\.(\d+))?(?:[eE]([+-]?\d+))?$');

/// Compares numbers in JSON by their value, even where a double cannot tell
/// them apart.
int compareNumbers(String a, String b) {
  // The sign, the power of ten of the first digit, and the digits.
  (int, int, String) parts(String s) {
    final m = _number.firstMatch(s)!, whole = m[2]!;
    final all = '$whole${m[3] ?? ''}', digits = all.replaceFirst(RegExp('^0+'), '');
    if (digits.isEmpty) return (0, 0, '');
    final given = m[4] ?? '0';
    final power = int.tryParse(given) ?? (given.startsWith('-') ? -1 << 60 : 1 << 60);
    return (
      m[1]!.isEmpty ? 1 : -1,
      power + whole.length - (all.length - digits.length),
      digits.replaceFirst(RegExp(r'0+$'), ''),
    );
  }

  final (sign, power, digits) = parts(a);
  final (sign2, power2, digits2) = parts(b);
  if (sign != sign2) return sign - sign2;
  return sign * (power != power2 ? power.compareTo(power2) : digits.compareTo(digits2));
}

/// JSON on one line, without blanks between its parts.
String _compact(String json) {
  final out = StringBuffer(), reader = _Reader(json);
  while (reader.i < json.length) {
    final from = reader.i, c = json.codeUnitAt(from);
    if (c == _quote) {
      reader._skipString();
      out.write(json.substring(from, reader.i));
    } else {
      if (!_blank(c)) out.writeCharCode(c);
      reader.i++;
    }
  }
  return out.toString();
}

/// Spreadsheets calculate what begins like this, the wide forms included.
final _formula = RegExp('^[=+\\-@\t\r\n＝＋－＠]');
final _harmless = RegExp(r'^-\d+(?:\.\d+)?$');

/// A string as a field. An apostrophe in front keeps a spreadsheet from taking
/// it for a formula, which a mere negative number is not.
String _csvText(String s) {
  if (s.isEmpty) return '""';
  return _csvField(_formula.hasMatch(s) && !_harmless.hasMatch(s) ? "'$s" : s);
}

String _csvField(String s) => s.contains(RegExp('[",\r\n]|^ | \$')) ? '"${s.replaceAll('"', '""')}"' : s;
