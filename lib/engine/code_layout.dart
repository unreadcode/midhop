import 'dart:math';
import 'dart:typed_data';

import 'format.dart';

/// What a text that is no JSON can be laid out as.
enum Syntax { html, xml, css, js }

Syntax? syntaxOf(String contentType) {
  final type = contentType.split(';').first.trim().toLowerCase();
  return switch (formatOf(type)) {
    'html' => Syntax.html,
    'xml' => Syntax.xml,
    'js' => Syntax.js,
    _ when type == 'image/svg+xml' => Syntax.xml,
    _ when type == 'text/css' => Syntax.css,
    _ => null,
  };
}

/// Longer texts are shown as they are.
const _longest = 5000000;

/// A text with the places where its colour changes.
class CodeText {
  CodeText._(this.text, this._starts, this._parts, this.brackets);

  final String text;
  final Int32List _starts;
  final Uint8List _parts;

  /// The places of an opening and its closing bracket or tag.
  final List<(int, int)> brackets;

  /// The coloured parts of the text between two places.
  List<(CodePart?, String)> parts(int from, int to) {
    var low = 0, high = _starts.length;
    while (low < high) {
      final middle = (low + high) ~/ 2;
      _starts[middle] <= from ? low = middle + 1 : high = middle;
    }
    final out = <(CodePart?, String)>[];
    for (var i = max(0, low - 1), at = from; at < to; i++) {
      final end = i + 1 < _starts.length ? min(to, _starts[i + 1]) : to;
      final part = i < _parts.length ? _parts[i] : 255;
      out.add((part == 255 ? null : CodePart.values[part], text.substring(at, end)));
      at = end;
    }
    return out;
  }
}

/// Lays out code and markup. Only white space changes, so what one reads is
/// what was sent. Scripts and style sheets that have lines already keep them.
/// Returns null if it would not help.
CodeText? layOut(String text, Syntax syntax) {
  if (text.length > _longest || text.trim().isEmpty) return null;
  final out = _Out();
  switch (syntax) {
    case Syntax.js:
      _Script(out, text, 0).run();
    case Syntax.css:
      _style(out, text, 0);
    case Syntax.html || Syntax.xml:
      if (!_Markup(out, text, html: syntax == Syntax.html).run()) return null;
  }
  return out.done();
}

class _Out {
  final _text = StringBuffer();
  final _starts = <int>[], _parts = <int>[], _open = <int>[], _brackets = <(int, int)>[];

  void write(String text, [CodePart? part]) {
    if (text.isEmpty) return;
    final code = part?.index ?? 255;
    if (_parts.isEmpty || _parts.last != code) {
      _starts.add(_text.length);
      _parts.add(code);
    }
    _text.write(text);
  }

  void line(int level, [int more = 0]) {
    if (_text.isEmpty) return;
    _text.write('\n');
    // Endless nesting must not take endless room.
    _text.write('  ' * min(level, 100));
    if (more > 0) _text.write(' ' * more);
  }

  void open() => _open.add(_text.length);
  void close() {
    if (_open.isNotEmpty) _brackets.add((max(0, _open.removeLast() - 1), _text.length));
  }

  CodeText done() => CodeText._('$_text', Int32List.fromList(_starts), Uint8List.fromList(_parts), _brackets);
}

/// Whether a text has so few lines that it was made for machines.
bool _squeezed(String text) =>
    text.length > 100 * ('\n'.allMatches(text.trim()).length + 1) || !text.trim().contains('\n');

/// The indentation that all lines but the first share.
int _shared(String text) {
  var least = 1000;
  for (final m in RegExp(r'\n([ \t]*)(?=[^\s])').allMatches(text)) {
    least = min(least, m[1]!.length);
  }
  return least == 1000 ? 0 : least;
}

/// Writes white space of a text that keeps its lines.
void _keep(_Out out, String space, int level, int shared) {
  final last = space.lastIndexOf('\n');
  if (last < 0) return out.write(space);
  for (var n = '\n'.allMatches(space).length; n > 1; n--) {
    out.line(0);
  }
  out.line(level, max(0, space.length - last - 1 - shared));
}

// Style sheets

final _styleToken = RegExp(
  r'''\s+|/\*[^]*?(?:\*/|$)|"(?:[^"\\\n]|\\[^])*"?|'(?:[^'\\\n]|\\[^])*'?|url\(\s*[^"'\s)][^)]*\)?|[{}();:,]|(?:[^\s{}();:,"'/\\]|\\[^]|/(?!\*)|\\$)+''',
  caseSensitive: false,
);
final _amount = RegExp(r'^(?:[-+]?\.?\d[\w.%+-]*|#[\da-fA-F]{3,8})$');

void _style(_Out out, String text, int level) {
  final squeezed = _squeezed(text), shared = squeezed ? 0 : _shared(text);
  final tokens = [for (final m in _styleToken.allMatches(squeezed ? text : text.trim())) m[0]!];
  bool blank(String t) => t.trim().isEmpty;
  var depth = level;
  // One rule, declaration or bracket after the other.
  for (var i = 0; i < tokens.length;) {
    if (blank(tokens[i])) {
      if (!squeezed) _keep(out, tokens[i], level, shared);
      i++;
      continue;
    }
    if (tokens[i].startsWith('/*')) {
      if (squeezed) out.line(depth);
      out.write(tokens[i++], CodePart.mark);
      continue;
    }
    if (tokens[i] == '}') {
      depth = max(level, depth - 1);
      final empty = i > 0 && tokens[i - 1] == '{';
      if (squeezed && !empty) out.line(depth);
      out.close();
      out.write('}', CodePart.mark);
      i++;
      if (squeezed && depth == level && i < tokens.length) out.line(0);
      continue;
    }
    var end = i, round = 0;
    for (; end < tokens.length; end++) {
      final t = tokens[end];
      if (t == '(') round++;
      if (t == ')') round--;
      if (t == '{' || t == '}' || (t == ';' && round <= 0)) break;
    }
    final rule = end < tokens.length && tokens[end] == '{', at = tokens[i].startsWith('@');
    if (squeezed) out.line(depth);
    var named = false; // the colon of the declaration is behind
    for (round = 0; i < end; i++) {
      final t = tokens[i];
      if (blank(t)) {
        if (!squeezed) {
          _keep(out, t, level, shared);
        } else if (i + 1 < end && !(named && tokens[i - 1] == ':') && tokens[i - 1] != ',') {
          out.write(' ');
        }
        continue;
      }
      if (t == '(') round++;
      if (t == ')') round--;
      final colon = t == ':' && !rule && !at && !named;
      out.write(t, switch (t) {
        '(' || ')' || ':' || ',' || ';' => CodePart.mark,
        _ when t.startsWith('/*') => CodePart.mark,
        _ when t[0] == '"' || t[0] == "'" || t.toLowerCase().startsWith('url(') => CodePart.text,
        _ when t[0] == '@' => CodePart.word,
        _ when (rule && !at) || (!rule && !at && !named) => CodePart.name,
        _ when _amount.hasMatch(t) => CodePart.value,
        _ => null,
      });
      if (colon) named = true;
      if (!squeezed || i + 1 >= end) continue;
      if (colon) out.write(' ');
      if (t == ',') rule && !at && round == 0 ? out.line(depth) : out.write(' ');
    }
    if (end == tokens.length) break;
    i = end;
    if (tokens[i] == ';') {
      out.write(';', CodePart.mark);
      i++;
    } else if (rule) {
      if (squeezed && !blank(tokens[max(0, i - 1)])) out.write(' ');
      out.write('{', CodePart.mark);
      out.open();
      depth++;
      i++;
    }
  }
}

// Scripts

enum _Kind { comment, text, template, regex, number, word, mark }

/// A bracket that is open, or the script itself.
class _Bracket {
  _Bracket(this.sign, {this.level = 0, this.head = '', this.block = false, this.control = false, this.type = false});

  final String sign;

  /// The indentation of what is in it.
  final int level;

  /// The word before a round bracket, or the one that a block belongs to.
  final String head;

  /// Holds statements, and not the fields of an object.
  final bool block;

  /// Ends a statement, so that nothing goes on behind it.
  final bool control;

  /// Holds the members of a class.
  final bool type;

  /// The question marks that wait for their colon.
  int choices = 0;

  /// Behind the first "case" of a switch.
  bool cases = false;

  int get statement => cases ? level + 1 : level;
  bool get lines => sign == '{' || sign.isEmpty;
}

class _Script {
  _Script(this.out, this.text, this.base);

  final _Out out;
  final String text;
  final int base;

  static final _space = RegExp(r'[\s\ufeff]+');
  static final _word = RegExp(r'(?:[#@]?(?:[\w$\u0080-\uffff]|\\u(?:\{[\da-fA-F]+\}|[\da-fA-F]{4}))+)');
  static final _number = RegExp(r'0[xXbBoO][\da-fA-F_]+n?|(?:\d[\d_]*(?:\.[\d_]*)?|\.\d[\d_]*)(?:[eE][+-]?\d+)?n?');
  static final _quoted = RegExp(r'''"(?:[^"\\\n]|\\[^])*"?|'(?:[^'\\\n]|\\[^])*'?''');
  static final _comment = RegExp(r'//[^\n\r\u2028\u2029]*|/\*[^]*?(?:\*/|$)|^#![^\n]*');
  static final _regex = RegExp(r'/(?:[^/\\\[\n\r]|\\[^\n\r]|\[(?:[^\]\\\n\r]|\\[^\n\r])*\])+/\w*');
  static final _mark = RegExp(
    r'>>>=|\.\.\.|===|!==|\*\*=|<<=|>>=|>>>|&&=|\|\|=|\?\?=|=>|==|!=|<=|>=|&&|\|\||\?\?|\?\.(?!\d)|\+\+|--|[-+*/%&|^]=|<<|>>|\*\*|[^]',
  );

  /// Words that something has to follow.
  static const _waiting = {
    'return', 'typeof', 'case', 'in', 'of', 'delete', 'void', 'throw', 'new', 'else', 'do', 'instanceof', 'yield', //
    'await', 'extends', 'default', 'export', 'import', 'const', 'let', 'var', 'if', 'for', 'while', 'switch',
    'catch', 'try', 'finally', 'with', 'async', 'from', 'as',
  };
  static const _keywords = {
    ..._waiting, 'function', 'class', 'this', 'super', 'break', 'continue', 'static', 'get', 'set', 'debugger', //
  };
  static const _values = {'true', 'false', 'null', 'undefined', 'NaN', 'Infinity'};
  static const _controls = {'if', 'for', 'while', 'with', 'switch', 'catch'};
  static const _alone = {'else', 'do', 'try', 'finally', 'catch', 'static'};

  late final _open = [_Bracket('', level: base, block: true)];

  // What came last, without comments.
  String _last = '';
  _Kind? _kind;

  /// Whether a value ended there, and what an ended bracket was.
  bool _value = false, _unary = false;

  /// The word that came last is what an object calls something, and the last
  /// colon belongs to a question mark.
  bool _name = false, _choice = false;
  _Bracket? _closed;

  /// The class whose bracket has not come yet, by the brackets around it.
  int _class = -1;

  /// The same for a function or class that is a statement of its own.
  int _declared = -1;

  /// Ends of templates, which hold code themselves.
  int _template(int at) {
    var i = at + 1;
    final braces = <int>[]; // open ones for each template around
    while (i < text.length) {
      final c = text[i];
      if (braces.isEmpty || braces.last < 0) {
        if (c == '\\') {
          i += 2;
        } else if (c == '`') {
          i++;
          if (braces.isEmpty) return i;
          braces.removeLast();
        } else if (text.startsWith(r'${', i)) {
          braces.add(0);
          i += 2;
        } else {
          i++;
        }
      } else if (_quoted.matchAsPrefix(text, i) ?? _comment.matchAsPrefix(text, i) case final m? when m.end > i) {
        i = m.end;
      } else {
        i++;
        if (c == '`') braces.add(-1);
        if (c == '{') braces.last++;
        if (c == '}' && braces.last-- == 0) braces.removeLast();
      }
    }
    return text.length;
  }

  (_Kind, int) _next(int at) {
    final c = text[at];
    if (_comment.matchAsPrefix(text, at) case final m?) return (_Kind.comment, m.end);
    if (c == '"' || c == "'") return (_Kind.text, _quoted.matchAsPrefix(text, at)!.end);
    if (c == '`') return (_Kind.template, _template(at));
    if (_number.matchAsPrefix(text, at) case final m?) return (_Kind.number, m.end);
    if (_word.matchAsPrefix(text, at) case final m?) return (_Kind.word, m.end);
    if (c == '/' && !_value) {
      if (_regex.matchAsPrefix(text, at) case final m?) return (_Kind.regex, m.end);
    }
    return (_Kind.mark, _mark.matchAsPrefix(text, at)!.end);
  }

  void run() {
    final squeezed = _squeezed(text), shared = squeezed ? 0 : _shared(text);
    var level = base, at = 0, broken = false, first = true;
    String? comment; // the last thing was one
    void line(int to) => out.line(level = to);
    final end = squeezed ? text.length : text.trimRight().length;
    while (at < end) {
      if (_space.matchAsPrefix(text, at) case final m?) {
        if (!squeezed && !first) _keep(out, text.substring(at, min(end, m.end)), base, shared);
        broken = broken || RegExp('[\n\r]').hasMatch(m[0]!);
        at = m.end;
        continue;
      }
      final (kind, stop) = _next(at);
      final token = text.substring(at, stop);
      at = stop;
      final top = _open.last;
      if (kind == _Kind.comment) {
        if (squeezed && !first) {
          comment != null && (broken || comment.startsWith('//')) || broken || _breaks(token, top)
              ? line(top.statement)
              : out.write(' ');
        }
        out.write(token, CodePart.mark);
        comment = token;
        broken = first = false;
        continue;
      }
      final closing = kind == _Kind.mark && (token == '}' || token == ')' || token == ']');
      final word = kind == _Kind.word, name = word && (_last == '.' || _last == '?.');
      final label = word && !name && top.head == 'switch' && top.block && (token == 'case' || token == 'default');
      if (squeezed && !first) {
        if (comment != null && (broken || comment.startsWith('//'))) {
          line(
            token == '}'
                ? _outer(top)
                : top.lines
                ? top.statement
                : level,
          );
        } else if (token == '}' && top.sign == '{') {
          if (_last != '{' || comment != null) line(_outer(top));
        } else if (label) {
          line(top.level);
        } else if (_breaks(token, top, kind: kind) || (broken && top.lines && _ends(token, kind))) {
          line(_last == ',' && top.block ? top.statement + 1 : top.statement);
        } else if (_spaced(token, kind, top) || comment != null) {
          out.write(' ');
        }
      }
      comment = null;
      broken = first = false;

      _Bracket? closed;
      if (closing && _open.length > 1) {
        closed = _open.removeLast();
        if (token != ')') out.close();
      }
      out.write(token, switch (kind) {
        _Kind.text || _Kind.template || _Kind.regex => CodePart.text,
        _Kind.number => CodePart.value,
        _Kind.word when !name && _values.contains(token) => CodePart.value,
        _Kind.word when !name && _keywords.contains(token) => CodePart.word,
        _Kind.word => null,
        _ => CodePart.mark,
      });

      if (kind == _Kind.mark) {
        switch (token) {
          case '(' || '[':
            if (token == '[') out.open();
            _open.add(_Bracket(token, level: level, head: _kind == _Kind.word && !_name ? _last : ''));
          case '{':
            out.open();
            final type = _class == _open.length;
            if (type) _class = -1;
            final after = _closed?.sign == '(' ? _closed!.head : '';
            final alone = _kind == _Kind.word && _alone.contains(_last);
            final start = _starts(top), declared = _declared == _open.length;
            if (declared) _declared = -1;
            final block =
                type || _last == ')' || _last == '=>' || alone || start || (_last == ':' && top.cases && !_choice);
            final control = start || alone || declared || _controls.contains(after) || (top.type && block);
            _open.add(
              _Bracket('{', level: level + 1, head: alone ? _last : after, block: block, control: control, type: type),
            );
          case '?':
            top.choices++;
          case ':':
            _choice = top.choices > 0;
            if (_choice) top.choices--;
          case ';':
            top.choices = 0;
        }
      }
      if (label) top.cases = true;
      if (word && !name && (token == 'class' || token == 'function')) {
        if (token == 'class') _class = _open.length;
        if (_starts(top) || const {'async', 'export', 'default'}.contains(_last)) _declared = _open.length;
      }

      final unary = kind == _Kind.mark && !_value && const {'+', '-', '!', '~', '++', '--', '...'}.contains(token);
      _value = switch (kind) {
        _Kind.word => name || !_waiting.contains(token),
        _Kind.mark => switch (token) {
          ']' => true,
          ')' => !_controls.contains(closed?.head) || closed?.head == 'catch',
          '}' => !(closed?.control ?? false),
          '++' || '--' => _value,
          _ => false,
        },
        _ => true,
      };
      _unary = unary;
      _closed = closed;
      _last = token;
      _name = name;
      _kind = kind;
    }
  }

  /// Whether a statement starts behind what came last.
  bool _starts(_Bracket top) =>
      _last.isEmpty || _last == ';' || (_last == '{' && top.block) || ((_last == '}' || _last == ')') && !_value);

  /// The indentation of the line that ends [bracket].
  int _outer(_Bracket bracket) => max(base, bracket.level - 1);

  /// Whether a new line starts between what came last and [token].
  bool _breaks(String token, _Bracket top, {_Kind? kind}) {
    if (_kind != _Kind.mark || !top.lines) return false;
    switch (_last) {
      case '{' || ';':
        return true;
      case ',':
        return true;
      case ':':
        return top.cases && !_choice && token != '{';
      case '}':
        if (_closed == null) return true;
        final control = _closed!.control;
        if (kind == _Kind.word) {
          return !(const {'else', 'catch', 'finally', 'in', 'of', 'from', 'instanceof', 'as'}.contains(token) ||
              (token == 'while' && _closed!.head == 'do'));
        }
        if (kind != _Kind.mark) return kind != _Kind.template || control;
        return switch (token) {
          '{' || '!' || '~' || '++' || '--' || '@' => true,
          '(' || '[' || '+' || '-' || '*' || '...' => control,
          _ => false,
        };
    }
    return false;
  }

  /// Whether a line that ended before [token] ended the statement as well.
  bool _ends(String token, _Kind kind) {
    if (const {'return', 'break', 'continue', 'throw', 'yield'}.contains(_last)) return true;
    if (!_value && _last != ')' && _last != '}') return false;
    return switch (kind) {
      _Kind.word => !const {'in', 'of', 'instanceof', 'as'}.contains(token),
      _Kind.mark => const {'!', '~', '++', '--'}.contains(token) || (token == '{' && _last != ')'),
      _Kind.template => false,
      _ => true,
    };
  }

  /// Whether there is a space between what came last and [token].
  bool _spaced(String token, _Kind kind, _Bracket top) {
    final mark = kind == _Kind.mark, before = _kind == _Kind.mark;
    final waiting = _kind == _Kind.word && _waiting.contains(_last) && !_value;
    if (mark) {
      switch (token) {
        case ',' || ';' || ')' || ']':
          return false;
        case '.' || '?.':
          // "1.a" would be another number.
          return _kind == _Kind.number && RegExp(r'^[\d_]+$').hasMatch(_last);
        case ':':
          return top.choices > 0;
      }
    }
    if (before) {
      if (_unary && _last != '...') return token.startsWith(_last[0]) && const {'+', '-'}.contains(_last[0]);
      if (const {'(', '[', '.', '?.', '...', '{'}.contains(_last)) return false;
      if ((_last == '++' || _last == '--') && !_value) return false;
    }
    if (mark) {
      switch (token) {
        case '(':
          return waiting || (before && !_value && _last != ')' && _last != '}');
        case '[':
          return waiting || (before && !_value && _last != ']' && _last != '}');
        case '++' || '--':
          return !_value;
      }
      return true;
    }
    if (kind == _Kind.template) return waiting || (before && !_value);
    return true;
  }
}

// Markup

enum _What { element, text, comment, raw }

class _Node {
  _Node(this.what, this.source, [this.name = '']);

  final _What what;

  /// The tag, or all of it if it is no element.
  final String source;
  final String name;
  final children = <_Node>[];

  /// What stands between the tags of a script and the like.
  String? raw;
  String close = '';

  /// The width in one line, or null if it takes several.
  late final int? width = () {
    if (what != _What.element) return source.contains('\n') ? null : source.length;
    if (raw != null) return raw!.trim().isEmpty ? source.length + close.length : null;
    var sum = source.length + close.length;
    for (final child in children) {
      final w = child.width;
      if (w == null || (sum += w) > _Markup.widest) return null;
    }
    return sum;
  }();
}

class _Markup {
  _Markup(this.out, this.text, {required this.html});

  final _Out out;
  final String text;
  final bool html;

  static const widest = 110, _deepest = 300;

  static const _void = {
    'area', 'base', 'br', 'col', 'embed', 'hr', 'img', 'input', 'link', 'meta', 'param', 'source', 'track', 'wbr', //
  };
  static const _inline = {
    'a', 'abbr', 'b', 'bdi', 'bdo', 'big', 'br', 'button', 'cite', 'code', 'data', 'del', 'dfn', 'em', 'font', 'i', //
    'img', 'input', 'ins', 'kbd', 'label', 'mark', 'output', 'q', 's', 'samp', 'small', 'span', 'strong', 'sub',
    'sup', 'time', 'tt', 'u', 'var', 'wbr',
  };
  static const _raw = {'script', 'style', 'pre', 'textarea'};

  /// What ends an element whose end tag may be left out, and what it cannot leave.
  static const _ending = {
    'li': ({'li'}, {'ul', 'ol', 'menu'}),
    'dt': ({'dt', 'dd'}, {'dl'}),
    'dd': ({'dt', 'dd'}, {'dl'}),
    'tr': ({'tr', 'td', 'th'}, {'table'}),
    'td': ({'td', 'th'}, {'table', 'tr'}),
    'th': ({'td', 'th'}, {'table', 'tr'}),
    'tbody': ({'thead', 'tbody', 'tr', 'td', 'th'}, {'table'}),
    'tfoot': ({'thead', 'tbody', 'tr', 'td', 'th'}, {'table'}),
    'option': ({'option'}, {'select', 'datalist', 'optgroup'}),
  };
  static const _endsParagraph = {
    'address', 'article', 'aside', 'blockquote', 'div', 'dl', 'fieldset', 'footer', 'form', 'h1', 'h2', 'h3', 'h4', //
    'h5', 'h6', 'header', 'hr', 'main', 'nav', 'ol', 'p', 'pre', 'section', 'table', 'ul',
  };

  static final _name = RegExp(r'</?([^\s/>]+)');
  static final _space = RegExp(r'\s+');

  /// Returns false if it is nested too deeply to be read that way.
  bool run() {
    final root = _parse();
    if (root == null) return false;
    _children(root, 0);
    return true;
  }

  /// The end of the tag at [at], or -1.
  int _endOfTag(int at) {
    var quote = '', value = false;
    for (var i = at + 1; i < text.length; i++) {
      final c = text[i];
      if (quote.isNotEmpty) {
        if (c == quote) quote = '';
      } else if (c == '>') {
        return i + 1;
      } else if ((c == '"' || c == "'") && value) {
        quote = c;
        value = false;
      } else if (c == '=') {
        value = true;
      } else if (c.trim().isNotEmpty) {
        value = false;
      }
    }
    return -1;
  }

  _Node? _parse() {
    final root = _Node(_What.element, ''), open = [root];
    var plain = 0;
    void addText(int to) {
      if (to <= plain) return;
      var s = text.substring(plain, to);
      if (s.trim().isEmpty) {
        // Between words of a sentence it counts.
        if (html && open.last.children.isNotEmpty) open.last.children.add(_Node(_What.text, ' '));
        return;
      }
      s = html ? s.replaceAll(_space, ' ') : s.trim();
      open.last.children.add(_Node(_What.text, s));
    }

    for (var at = 0; ;) {
      at = text.indexOf('<', at);
      if (at < 0 || at + 1 >= text.length) break;
      int past(String end) => switch (text.indexOf(end, at)) {
        < 0 => text.length,
        final i => i + end.length,
      };
      final next = text[at + 1];
      if (next == '!' || next == '?') {
        final int end;
        if (text.startsWith('<!--', at)) {
          end = past('-->');
        } else if (text.startsWith('<![CDATA[', at)) {
          end = past(']]>');
        } else if (next == '?') {
          end = past(html ? '>' : '?>');
        } else {
          final close = past('>'), inner = text.indexOf('[', at);
          end = inner >= 0 && inner < close ? past(']>') : close;
        }
        addText(at);
        final cdata = text.startsWith('<![CDATA[', at);
        open.last.children.add(_Node(cdata ? _What.raw : _What.comment, text.substring(at, end)));
        at = plain = end;
        continue;
      }
      if (!RegExp(r'[A-Za-z_/\u0080-\uffff]').hasMatch(next)) {
        at++;
        continue;
      }
      var end = _endOfTag(at);
      if (end < 0) break;
      final tag = text.substring(at, end), found = _name.firstMatch(tag);
      if (found == null) {
        at = end;
        continue;
      }
      addText(at);
      final name = html ? found[1]!.toLowerCase() : found[1]!;
      if (next == '/') {
        final i = open.lastIndexWhere((n) => n.name == name);
        if (i > 0) {
          open[i].close = tag;
          open.length = i;
        } else {
          open.last.children.add(_Node(_What.comment, tag)); // ends nothing
        }
        at = plain = end;
        continue;
      }
      if (html) {
        if (_ending[name] case (final ended, final within)?) {
          for (var i = open.length - 1; i > 0 && !within.contains(open[i].name); i--) {
            if (ended.contains(open[i].name)) open.length = i;
          }
        } else if (_endsParagraph.contains(name) && open.last.name == 'p') {
          open.removeLast();
        }
      }
      final node = _Node(_What.element, tag, name);
      open.last.children.add(node);
      if (html && _raw.contains(name)) {
        final close = RegExp('</$name[^>]*>', caseSensitive: false).allMatches(text, end).firstOrNull;
        node.raw = text.substring(end, close?.start ?? text.length);
        node.close = close?[0] ?? '';
        end = close?.end ?? text.length;
      } else if (!tag.endsWith('/>') && !(html && _void.contains(name))) {
        open.add(node);
        if (open.length > _deepest) return null;
      }
      at = plain = end;
    }
    addText(text.length);
    return root;
  }

  void _children(_Node parent, int level) {
    final all = parent.children;
    for (var i = 0; i < all.length;) {
      // Words and what is among them stay in one line if there is room.
      var end = i, width = 0;
      while (html && end < all.length && _flows(all[end]) && (width += all[end].width ?? widest + 1) <= widest) {
        end++;
      }
      if (end < all.length && _flows(all[end])) end = i; // the rest would not fit
      while (end > i && _blank(all[end - 1])) {
        end--;
      }
      if (_blank(all[i])) {
        i++;
      } else if (end > i) {
        out.line(level);
        for (var n = i; n < end; n++) {
          _flat(all[n], first: n == i, last: n == end - 1);
        }
        i = end;
      } else {
        out.line(level);
        _node(all[i++], level);
      }
    }
  }

  bool _blank(_Node n) => n.what == _What.text && n.source.trim().isEmpty;
  bool _flows(_Node n) => n.what == _What.text || (n.what == _What.element && _inline.contains(n.name));

  /// Whether the element fits into one line and reads well there.
  bool _short(_Node n) =>
      n.width != null && n.width! <= widest && n.children.every(html ? _flows : (c) => c.what == _What.text);

  void _flat(_Node n, {bool first = false, bool last = false}) {
    if (n.what != _What.element) {
      final from = first ? n.source.trimLeft() : n.source;
      return out.write(last ? from.trimRight() : from, n.what == _What.comment ? CodePart.mark : null);
    }
    _tag(n.source);
    for (final child in n.children) {
      _flat(child);
    }
    _tag(n.close);
  }

  void _node(_Node n, int level) {
    if (n.what == _What.comment && n.source.startsWith(RegExp('<[?!][A-Za-z]'))) {
      return out.write(n.source, CodePart.mark);
    }
    if (n.what != _What.element) {
      final lines = n.source.trim().split('\n'), shared = _shared(n.source);
      for (final (i, line) in lines.indexed) {
        if (i > 0) out.line(level);
        // The last bracket of CDATA counts as text.
        out.write(
          i == 0 || n.what == _What.raw ? line : line.substring(min(shared, line.length - line.trimLeft().length)),
          n.what == _What.comment ? CodePart.mark : null,
        );
      }
      return;
    }
    if (n.raw case final raw? when raw.trim().isNotEmpty) {
      _tag(n.source);
      if (n.name == 'pre' || n.name == 'textarea') {
        out.write(raw);
        return _tag(n.close);
      }
      out.open();
      final type = RegExp(r'''\stype\s*=\s*["']?([^"'\s>]+)''', caseSensitive: false).firstMatch(n.source)?[1];
      if (n.name == 'style') {
        if (!_squeezed(raw.trim())) out.line(level + 1); // else each rule has its own
        _style(out, raw.trim(), level + 1);
      } else if (type != null && type.toLowerCase().contains('json')) {
        for (final line in (indentJson(raw) ?? raw.trim()).split('\n')) {
          out.line(level + 1);
          for (final (part, text) in jsonParts(line)) {
            out.write(text, part);
          }
        }
      } else if (type == null || type == 'module' || syntaxOf(type) == Syntax.js) {
        out.line(level + 1);
        _Script(out, raw.trim(), level + 1).run();
      } else {
        for (final line in raw.trim().split('\n')) {
          out.line(level + 1);
          out.write(line);
        }
      }
      out.line(level);
      out.close();
      return _tag(n.close);
    }
    if (_short(n)) return _flat(n);
    _tag(n.source);
    if (n.children.isEmpty) return _tag(n.close);
    out.open();
    // What is in the document as a whole needs no room of its own.
    _children(n, html && n.name == 'html' ? level : level + 1);
    if (n.close.isNotEmpty) out.line(level);
    out.close();
    _tag(n.close);
  }

  static final _piece = RegExp(r'''\s+|=|"[^"]*"|'[^']*'|/?>|<\/?|[^\s=<>/]+|[^]''');

  void _tag(String tag) {
    var named = false, value = false;
    for (final m in _piece.allMatches(tag)) {
      final s = m[0]!;
      if (s.trim().isEmpty) {
        if (!tag.startsWith(RegExp(r'\s*/?>'), m.end)) out.write(' ');
        continue;
      }
      if (s == '=' && !value) {
        out.write(s, CodePart.mark);
        value = true;
        continue;
      }
      if (s == '<' || s == '</' || ((s == '>' || s == '/>') && m.end == tag.length)) {
        out.write(s, CodePart.mark);
      } else if (!named) {
        out.write(s, CodePart.word);
        named = true;
      } else {
        out.write(s, value ? CodePart.text : null);
        // A value without quotes ends at the next space.
        if (value && !tag.startsWith(RegExp(r'[^\s>]'), m.end)) value = false;
      }
      if (value && (s[0] == '"' || s[0] == "'")) value = false;
    }
  }
}
