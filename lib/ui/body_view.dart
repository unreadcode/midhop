import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/graphql.dart';
import '../engine/json_path.dart';
import '../engine/json_table.dart';
import '../engine/models.dart';
import '../engine/proto_schema.dart';
import '../engine/protobuf.dart';
import '../engine/protos.dart';
import '../engine/take.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'commands.dart';
import 'context_menu.dart';
import 'copy_button.dart';
import 'json_table.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';
import 'windows.dart';

enum _Mode { query, formatted, table, text, hex }

/// The content type, what compresses messages, the body, the definitions, the
/// message to read it as, and the one that the address stands for.
typedef _Question = (String, String, Uint8List, ProtoSchema?, String, String?);

class BodyView extends StatefulWidget {
  const BodyView({
    super.key,
    required this.info,
    required this.data,
    required this.header,
    required this.running,
    required this.wrap,
    this.raw = false,
    this.wire,
    this.onSave,
    this.protos,
    this.url = '',
    this.response = true,
    this.onProtos,
    this.onKeep,
  });

  final BodyInfo info;
  final BodyData data;
  final String header;
  final bool running;

  /// Whether the data starts with the header, and is shown as it is.
  final bool raw;

  /// Whether long lines go on below, for all views at once.
  final ValueNotifier<bool> wrap;

  /// The bytes to show as such, if they are not those of [data].
  final Uint8List Function()? wire;

  /// Saves all of it to a file.
  final VoidCallback? onSave;

  /// What names the fields of Protobuf, by the address and the side.
  final Protos? protos;
  final String url;
  final bool response;

  /// Opens the place where .proto files are given.
  final VoidCallback? onProtos;

  /// Keeps a value as a variable, with the path to it if that is known.
  final void Function(String? path, String value)? onKeep;

  @override
  State<BodyView> createState() => _BodyViewState();
}

class _BodyViewState extends State<BodyView> {
  _Mode? _chosen;
  bool _binary = false;
  TextBody? _body;
  List<FormPart>? _form;

  /// The query of a GraphQL request that sends files along.
  String? _upload;
  Uint8List? _reading;

  /// Whether the body is Protobuf, the message it is read as or "", and all
  /// that it could be.
  bool _message = false;
  String _type = '';
  List<String> _types = const [];

  final _scroll = ScrollController(), _side = ScrollController();

  /// The line that was clicked last.
  int? _picked;
  Uint8List? _wire;

  /// The line at the top of the list when its offset is zero. Lines differ in
  /// height, so this is how to go to one far away.
  int _anchor = 0;
  final _folded = <int>{};

  /// The lines on screen, or null while nothing is folded.
  List<int>? _visible;

  /// The part of the JSON that the user asked for, how many values it has, and
  /// whether what was typed is a path.
  bool _choosing = false, _pathOk = true;
  Lines? _part;
  int _values = 0;

  /// The list of objects in the JSON or its part, and the part that is still
  /// looked through for one.
  JsonTable? _table;
  Lines? _tabling;
  final _tableKey = GlobalKey<JsonTableViewState>();
  final _path = TextEditingController();
  final _pathFocus = FocusNode();

  /// Answers of one address look alike, so the path stays for the next one.
  static final _paths = <String, String>{};

  bool _finding = false;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  List<int> _found = const [];
  int _current = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    widget.wrap.addListener(_wrapped);
    widget.protos?.addListener(_reread);
    _path.text = _paths[_address] ?? '';
    _choosing = _path.text.isNotEmpty;
    _read();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    widget.wrap.removeListener(_wrapped);
    widget.protos?.removeListener(_reread);
    _side.dispose();
    _scroll.dispose();
    _query.dispose();
    _path.dispose();
    _pathFocus.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(BodyView old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data) _read();
  }

  void _wrapped() => setState(() {});

  void _reread() {
    if (_message) setState(_read);
  }

  Uint8List get _hexBytes => _wire ??= widget.wire?.call() ?? widget.data.bytes;

  void _read() {
    final bytes = widget.data.bytes;
    _wire = null;
    _binary = !widget.raw && (widget.data.encoding.isNotEmpty || looksBinary(bytes));
    _form = widget.raw || widget.data.encoding.isNotEmpty || bytes.isEmpty ? null : parseForm(_contentType, bytes);
    _reading = null;
    _message = !widget.raw && widget.data.encoding.isEmpty && mayBeProtobuf(_contentType);
    _upload = _request && _form != null ? readUpload(_form!) : null;
    _types = const [];
    if (_binary && !_message) {
      _body = null;
      _table = null;
      if (_upload != null) _show(TextBody(Uint8List(0))); // the files are no text, but the query is
    } else if (bytes.length < (_message && !(widget.protos?.schema.isEmpty ?? true) ? 20000 : 200000)) {
      // Finding the types that fit takes one try for each.
      _show(_message ? _named(_protobuf(_question)) : _text((bytes, _request, _contentType)));
    } else {
      _reading = bytes;
      unawaited(_readAside(bytes));
    }
  }

  /// All that reading Protobuf takes. Sets the type.
  _Question get _question {
    final protos = widget.protos, schema = protos?.schema;
    final known = schema == null || schema.isEmpty
        ? null
        : schema.typeOf(widget.url, _contentType, response: widget.response);
    _type = protos?.chosen(widget.url, response: widget.response) ?? known ?? '';
    return (_contentType, _messageEncoding, widget.data.bytes, schema, _type, known);
  }

  bool get _request => !widget.response && !widget.raw;

  static TextBody _text((Uint8List, bool, String) q) => TextBody(q.$1, request: q.$2, contentType: q.$3)..table;

  static (TextBody, List<String>) _protobuf(_Question q) {
    final (contentType, encoding, bytes, schema, type, known) = q;
    final text = readProtobuf(contentType, encoding, bytes, schema: schema, type: type);
    final types = {
      if (schema != null && !schema.isEmpty && text != null) ...[
        if (known != null) known else ...fittingTypes(contentType, encoding, bytes, schema),
        if (type.isNotEmpty) type,
      ],
    };
    return (TextBody(bytes, shown: text)..table, types.toList());
  }

  TextBody _named((TextBody, List<String>) read) {
    _types = read.$2;
    return read.$1;
  }

  /// Reads a long body without holding up the window.
  Future<void> _readAside(Uint8List bytes) async {
    final (body, types) = _message
        ? await compute(_protobuf, _question)
        : (await compute(_text, (bytes, _request, _contentType)), const <String>[]);
    if (!mounted || _reading != bytes) return;
    setState(() {
      _reading = null;
      _types = types;
      _show(body);
    });
  }

  void _choose(String type) => setState(() {
    widget.protos!.choose(widget.url, type, response: widget.response);
    _anchor = 0;
    _picked = null;
    _read();
  });

  /// Packages are written in lower case, and left out where nothing is lost.
  List<(String, String)> get _typeNames {
    final short = {for (final type in _types) type: type.replaceFirst(RegExp(r'^([a-z0-9_]+\.)+'), '')};
    final clear = short.values.toSet().length == short.length;
    return [for (final type in _types) (type, clear ? short[type]! : type)];
  }

  void _show(TextBody body) {
    if (_upload case final text?) body.query = Lines(text, json: true);
    _body = body;
    _narrow();
  }

  String get _address => '${widget.response} ${widget.url.split('?').first}';

  /// The whole JSON, if it is what the formatted view shows.
  Lines? get _json =>
      (_mode == _Mode.formatted || _mode == _Mode.table) && _form == null && _body?.code == null ? _body?.pretty : null;

  void _narrow() {
    final json = _body?.code == null ? _body?.pretty : null, text = _path.text.trim();
    final path = JsonPath.parse(text);
    _pathOk = path != null;
    _part = null;
    _values = 0;
    if (_choosing && text.isNotEmpty && json != null && path != null) {
      final (found, count) = path.select(json) ?? ('', 0);
      _part = Lines(found, json: true);
      _values = count;
    }
    _tabulate();
    _folded.clear();
    _visible = null;
    _search();
  }

  void _tabulate() {
    final part = _part;
    _tabling = null;
    if (part == null || part.text.length < 200000) {
      _table = widget.raw || _form != null
          ? null
          : part == null
          ? _body?.table
          : JsonTable.read(part.text);
      return;
    }
    _table = null;
    _tabling = part;
    unawaited(
      compute(JsonTable.read, part.text).then((table) {
        if (!mounted || _tabling != part) return;
        setState(() {
          _tabling = null;
          _table = table;
        });
      }),
    );
  }

  /// Goes from the table to a place in its text.
  void _showFormatted(int offset) {
    setState(() {
      _chosen = _Mode.formatted;
      _search();
      _picked = _lines!.at(offset);
    });
    _goTo(_picked!);
  }

  void _choosePath(bool on, [String? path]) {
    setState(() {
      _choosing = on;
      if (!on) _path.clear();
      if (path != null) _path.text = path;
      _setPath();
    });
    if (on) _pathFocus.requestFocus();
  }

  void _setPath() {
    if (widget.url.isNotEmpty) {
      _path.text.trim().isEmpty ? _paths.remove(_address) : _paths[_address] = _path.text;
    }
    _anchor = 0;
    _picked = null;
    _narrow();
    if (_scroll.hasClients) _scroll.jumpTo(0);
  }

  final _menu = GlobalKey<ContextMenuState>();
  String _selected = '';

  /// What can be done with the selected text, and with the value in the line
  /// that was clicked.
  List<Widget> _menuItems() {
    final t = AppLocalizations.of(context), lines = _lines, line = _picked;
    void copy(String text) => unawaited(Clipboard.setData(ClipboardData(text: text)));
    Widget item(String label, VoidCallback run) => MenuItemButton(onPressed: run, child: Text(label));
    final selection = item(t.copy, () {
      final whole = lines != null && line != null && line < lines.length ? lines[line].trim() : '';
      if (_selected.isNotEmpty || whole.isNotEmpty) copy(_selected.isEmpty ? whole : _selected);
    });
    if (_json == null || lines == null || line == null || line >= lines.length) return [selection];
    final start = valueStart(lines, line);
    // In a list of what was found, the place in the whole is not known.
    final around = _part == null ? '' : _path.text.trim();
    final known = _part == null || JsonPath.parse(around)!.single;
    String path() => _within(around, pathOfLine(lines, start));

    final kept = widget.onKeep == null ? null : usableValue(valueAt(lines, start));
    return [
      selection,
      item(t.copyValue, () => copy(plainValue(valueAt(lines, start)))),
      if (known) ...[item(t.copyPath, () => copy(path())), item(t.onlyThis, () => _choosePath(true, path()))],
      if (kept != null) item('${t.keepValue}…', () => widget.onKeep!(known ? path() : null, kept)),
    ];
  }

  /// The path [here] in the part that is at [around].
  static String _within(String around, String here) {
    if (around.isEmpty || around == r'$') return here;
    return here == r'$' ? around : '$around${here.startsWith('[') ? '' : '.'}${here.replaceFirst(r'$.', '')}';
  }

  Lines? get _lines => switch (_mode) {
    _Mode.table => null,
    _Mode.query => _body?.query,
    _Mode.formatted => _part ?? _body?.pretty,
    _ => _body?.plain,
  };

  bool _key(KeyEvent e) {
    if (Command.of(e) != Command.findInBody) return false;
    if (_lines == null || !hasKeyboard(context)) return false;
    _find(true);
    return true;
  }

  void _find(bool on) {
    setState(() {
      _finding = on;
      if (!on) _query.clear();
      _search();
    });
    if (on) _queryFocus.requestFocus();
  }

  void _search() {
    final lines = _lines;
    _found = lines == null || !_finding ? const [] : findAll(lines.text, _query.text);
    _current = min(_current, max(0, _found.length - 1));
  }

  void _step(int by) {
    if (_found.isEmpty) return;
    setState(() => _current = (_current + by) % _found.length);
    final lines = _lines!, line = lines.at(_found[_current]);
    final column = _found[_current] - lines.start(line);
    _goTo(line);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!_side.hasClients) return;
      final at = _side.position;
      _side.jumpTo((column * _Guides.char - at.viewportDimension / 2).clamp(0, at.maxScrollExtent));
    });
  }

  void _goTo(int line) {
    final lines = _lines!;
    setState(() {
      final before = _folded.length;
      _folded.removeWhere((i) => i < line && lines.folds[i]! >= line);
      if (_folded.length != before) _unfold(lines);
      final visible = _visible;
      _anchor = visible == null ? line : max(0, visible.indexOf(line));
    });
    // Leave a few lines above it in sight.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) _scroll.jumpTo(max(_scroll.position.minScrollExtent, -80));
    });
  }

  void _fold(int line) => setState(() {
    if (!_folded.remove(line)) _folded.add(line);
    _unfold(_lines!);
  });

  void _unfold(Lines lines) {
    if (_folded.isEmpty) {
      _visible = null;
      return;
    }
    final visible = <int>[];
    for (var i = 0; i < lines.length; i++) {
      visible.add(i);
      if (_folded.contains(i)) i = lines.folds[i]!;
    }
    _visible = visible;
  }

  String get _contentType => contentType(widget.header);

  /// What compresses the single messages of gRPC and Connect.
  String get _messageEncoding =>
      parseHeaders(widget.header)
          .where((h) => const {'grpc-encoding', 'connect-content-encoding'}.contains(h.$1.toLowerCase()))
          .firstOrNull
          ?.$2 ??
      '';

  bool get _image => RegExp('^image/(png|jpe?g|gif|webp|bmp)', caseSensitive: false).hasMatch(_contentType);

  _Mode get _mode {
    final options = _options;
    if (_chosen != null && options.contains(_chosen)) return _chosen!;
    // The path that is being typed must stay in sight.
    return _chosen == _Mode.table && options.contains(_Mode.formatted) ? _Mode.formatted : options.first;
  }

  List<_Mode> get _options => widget.raw
      ? const [_Mode.text, _Mode.hex]
      : [
          if (_body?.query != null) _Mode.query,
          if (_body?.pretty != null || _form != null || (_image && widget.data.encoding.isEmpty)) _Mode.formatted,
          if (_table != null || _tabling != null && _chosen == _Mode.table) _Mode.table,
          if (!_binary) _Mode.text,
          _Mode.hex,
        ];

  FutureOr<String> _shown() {
    return switch (_mode) {
      _Mode.formatted when _form != null => [for (final f in _form!) '${f.name}: ${f.file ?? f.value}'].join('\n'),
      _Mode.query => _body?.query?.text ?? '',
      _Mode.formatted => _lines?.text ?? '',
      _Mode.table => _tableKey.currentState?.csv() ?? '',
      _Mode.text => _body?.plain.text ?? '',
      _Mode.hex => [for (var i = 0; i * 16 < _hexBytes.length; i++) hexLine(_hexBytes, i)].join('\n'),
    };
  }

  Widget _line(BuildContext context, int i, _Mode mode) {
    final p = Palette.of(context), lines = _lines!, text = lines[i];
    final json = mode == _Mode.formatted || mode == _Mode.query,
        close = json ? lines.folds[i] : null,
        folded = _folded.contains(i);
    final content = !json
        ? Text.rich(
            TextSpan(children: _marked(p, i, widget.raw ? _rawParts(p, lines, i) : [(null, text)])),
            style: Type.mono,
            softWrap: widget.wrap.value,
          )
        : CustomPaint(
            painter: _Guides((text.length - text.trimLeft().length) ~/ 2, p.line),
            child: Text.rich(
              TextSpan(
                children: [
                  ..._marked(p, i, [
                    for (final (part, text)
                        in mode == _Mode.query
                            ? graphqlParts(text)
                            : _part != null
                            ? jsonParts(text)
                            : _body!.parts(i))
                      (part == null ? null : _codeColor(p, part), text),
                  ]),
                  if (folded)
                    TextSpan(
                      text: ' … ${lines[close!].trimLeft()}',
                      style: TextStyle(color: p.faint),
                    ),
                ],
              ),
              style: Type.mono,
              softWrap: widget.wrap.value,
            ),
          );
    final wrap = widget.wrap.value, picked = _picked == i, gutter = _gutter;
    final ground = picked ? Color.alphaBlend(p.hover, p.sheet) : p.sheet;
    // Numbers are not copied along with the text.
    final number = SelectionContainer.disabled(
      child: Container(
        decoration: BoxDecoration(
          color: wrap ? null : ground, // the text goes by below it
          border: Border(right: BorderSide(color: p.line)),
        ),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(
              child: Text(
                '${i + 1}',
                textAlign: TextAlign.right,
                maxLines: 1,
                style: Type.mono.copyWith(color: picked ? p.ink : p.hint),
              ),
            ),
            SizedBox(
              width: json ? 20 : 10,
              child: close == null
                  ? null
                  : Semantics(
                      button: true,
                      label: folded ? AppLocalizations.of(context).unfold : AppLocalizations.of(context).fold,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () => _fold(i),
                        child: SizedBox(
                          height: Type.mono.fontSize! * Type.mono.height!,
                          child: Icon(
                            folded ? CupertinoIcons.chevron_right : CupertinoIcons.chevron_down,
                            size: 9,
                            color: p.faint,
                          ),
                        ),
                      ),
                    ),
            ),
          ],
        ),
      ),
    );
    return Listener(
      onPointerDown: (_) {
        if (!picked) setState(() => _picked = i);
      },
      child: ColoredBox(
        color: picked ? p.hover : Colors.transparent,
        child: Stack(
          children: [
            Padding(
              padding: EdgeInsets.only(left: gutter + 8, right: 16),
              child: SizedBox(width: double.infinity, child: content),
            ),
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: gutter,
              child: wrap
                  ? number
                  : ListenableBuilder(
                      listenable: _side,
                      builder: (_, child) =>
                          Transform.translate(offset: Offset(_side.hasClients ? _side.offset : 0, 0), child: child),
                      child: number,
                    ),
            ),
          ],
        ),
      ),
    );
  }

  /// The width of the line numbers, up to the line beside them.
  double get _gutter =>
      (max(3, '${_lines!.length}'.length) * _Guides.char + (_mode == _Mode.formatted || _mode == _Mode.query ? 24 : 16))
          .roundToDouble();

  /// Colours the header, and a body in JSON.
  List<(Color?, String)> _rawParts(Palette p, Lines lines, int i) {
    final text = lines[i];
    // The header has the same lines as in the data, which ends them otherwise.
    if (lines.start(i) < _headerEnd) {
      return !lines.startsLine(i)
          ? [(null, text)]
          : [
              for (final (part, text) in headerParts(text))
                (
                  switch (part) {
                    HeaderPart.method => (p.methods[text.trim()] ?? p.otherMethod).$2,
                    HeaderPart.protocol => p.methods['GET']!.$2,
                    HeaderPart.status => signalColor(p, status: int.tryParse(text.trim()) ?? 0, failed: false),
                    HeaderPart.name => p.codeText,
                    HeaderPart.value => null,
                    HeaderPart.mark => p.faint,
                  },
                  text,
                ),
            ];
    }
    if (formatOf(_contentType.split(';').first.trim().toLowerCase()) != 'json' || !lines.isWhole(i)) {
      return [(null, text)];
    }
    return [for (final (part, text) in jsonParts(text)) (_codeColor(p, part), text)];
  }

  int get _headerEnd => widget.header.replaceAll('\r\n', '\n').trimRight().length;

  Color _codeColor(Palette p, CodePart part) => switch (part) {
    CodePart.name => p.codeName,
    CodePart.text => p.codeText,
    CodePart.value => p.codeValue,
    CodePart.mark => p.faint,
    CodePart.word => p.methods['GET']!.$2,
  };

  /// The parts of line [i] with everything the search found in it marked.
  List<InlineSpan> _marked(Palette p, int i, List<(Color?, String)> parts) {
    final all = _found;
    if (all.isEmpty) {
      return [
        for (final (color, text) in parts)
          TextSpan(
            text: text,
            style: TextStyle(color: color),
          ),
      ];
    }
    final out = <InlineSpan>[], length = _query.text.length;
    var at = _lines!.start(i);
    // The first one that ends behind the start of the line.
    var next = 0, high = all.length;
    while (next < high) {
      final middle = (next + high) ~/ 2;
      if (all[middle] + length <= at) {
        next = middle + 1;
      } else {
        high = middle;
      }
    }
    for (final (color, text) in parts) {
      final end = at + text.length;
      for (var from = at; from < end;) {
        final inside = next < all.length && all[next] <= from;
        final to = next >= all.length ? end : min(end, inside ? all[next] + length : all[next]);
        out.add(
          TextSpan(
            text: text.substring(from - at, to - at),
            style: !inside
                ? TextStyle(color: color)
                : next == _current
                ? TextStyle(color: p.onAccent, backgroundColor: p.accent)
                : TextStyle(color: color, backgroundColor: p.found),
          ),
        );
        if (inside && to == all[next] + length) next++;
        from = to;
      }
      at = end;
    }
    return out;
  }

  Widget _finder(AppLocalizations t, Palette p) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 6, 5, 0),
    child: Row(
      children: [
        Expanded(
          child: CallbackShortcuts(
            bindings: {
              const SingleActivator(LogicalKeyboardKey.escape): () => _find(false),
              const SingleActivator(LogicalKeyboardKey.enter): () => _step(1),
              const SingleActivator(LogicalKeyboardKey.enter, shift: true): () => _step(-1),
            },
            child: TextField(
              controller: _query,
              focusNode: _queryFocus,
              style: Type.body,
              decoration: fieldDecoration(p, hint: t.findInBody),
              onChanged: (_) {
                setState(() {
                  _current = 0;
                  _search();
                });
                if (_found.isNotEmpty) _step(0);
              },
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          _found.isNotEmpty
              ? '${_current + 1} / ${_found.length}${_found.length == 10000 ? '+' : ''}'
              : _query.text.isEmpty
              ? ''
              : t.noMatch,
          style: Type.small.merge(Type.figures).copyWith(color: p.faint),
        ),
        for (final (tip, icon, run) in [
          (t.previousMatch, CupertinoIcons.chevron_up, _found.isEmpty ? null : () => _step(-1)),
          (t.nextMatch, CupertinoIcons.chevron_down, _found.isEmpty ? null : () => _step(1)),
          (t.close, CupertinoIcons.xmark, () => _find(false)),
        ])
          IconButton(tooltip: tip, icon: Icon(icon, size: 13), onPressed: run),
      ],
    ),
  );

  Widget _chooser(AppLocalizations t, Palette p) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 6, 5, 0),
    child: Row(
      children: [
        Expanded(
          child: CallbackShortcuts(
            bindings: {const SingleActivator(LogicalKeyboardKey.escape): () => _choosePath(false)},
            child: TextField(
              controller: _path,
              focusNode: _pathFocus,
              style: Type.mono,
              decoration: fieldDecoration(p, hint: 'data.items[*].name'),
              onChanged: (_) => setState(_setPath),
            ),
          ),
        ),
        const SizedBox(width: 10),
        Text(
          !_pathOk
              ? t.notAPath
              : _part == null
              ? ''
              : _values == 0
              ? t.noMatch
              : t.valueCount(_values),
          style: Type.small.merge(Type.figures).copyWith(color: _pathOk ? p.faint : p.warning),
        ),
        IconButton(
          tooltip: t.showAll,
          icon: const Icon(CupertinoIcons.xmark, size: 13),
          onPressed: () => _choosePath(false),
        ),
      ],
    ),
  );

  /// As many bytes in a line as there is room for.
  Widget _hex() => LayoutBuilder(
    builder: (context, box) {
      final p = Palette.of(context), bytes = _hexBytes, char = _Guides.char;
      final digits = max(4, (bytes.length - 1).toRadixString(16).length);
      // Each group has eleven characters and two between it and the next, and
      // its text takes four.
      final gutter = (14 + digits * char + 10).roundToDouble();
      final room = (box.maxWidth - gutter - 10 - 16) / char;
      final each = ((room - 1) ~/ 17).clamp(1, 8) * 4;
      return _list(
        _Mode.hex,
        gutter: gutter,
        count: (bytes.length + each - 1) ~/ each,
        line: (i) {
          final (hex, text) = hexGroups(bytes, i * each, each);
          return Row(
            children: [
              SelectionContainer.disabled(
                child: SizedBox(
                  width: gutter + 10,
                  child: Padding(
                    padding: const EdgeInsets.only(left: 14),
                    child: Text(
                      (i * each).toRadixString(16).toUpperCase().padLeft(digits, '0'),
                      maxLines: 1,
                      style: Type.mono.copyWith(color: p.hint),
                    ),
                  ),
                ),
              ),
              CustomPaint(
                painter: _Groups(each ~/ 4, p.line),
                child: SizedBox(
                  width: (each ~/ 4 * 13 + 1) * char,
                  child: Text(hex, maxLines: 1, softWrap: false, style: Type.mono),
                ),
              ),
              Expanded(
                child: Text(text, maxLines: 1, softWrap: false, style: Type.mono.copyWith(color: p.codeText)),
              ),
            ],
          );
        },
      );
    },
  );

  Widget _list(_Mode mode, {required double gutter, int? count, Widget Function(int)? line}) {
    final p = Palette.of(context), lines = _lines, sideways = line == null && !widget.wrap.value;
    count ??= _visible?.length ?? _lines!.length;
    line ??= (i) => _line(context, _visible?[i] ?? i, mode);
    final anchor = min(_anchor, max(0, count - 1));
    const center = ValueKey('anchor');
    final view = CustomScrollView(
      key: ValueKey(mode),
      controller: _scroll,
      center: center,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.only(top: 8),
          sliver: SliverList.builder(itemCount: anchor, itemBuilder: (_, i) => line!(anchor - 1 - i)),
        ),
        SliverPadding(
          key: center,
          padding: EdgeInsets.only(top: anchor == 0 ? 8 : 0, bottom: 12),
          sliver: SliverList.builder(itemCount: count - anchor, itemBuilder: (_, i) => line!(anchor + i)),
        ),
      ],
    );
    return CustomPaint(
      // Goes on below the last line.
      painter: _Edge(gutter, p.line),
      child: ContextMenu(
        key: _menu,
        byClick: false,
        items: _menuItems,
        child: Listener(
          onPointerDown: (e) {
            if (e.buttons == kSecondaryButton) _menu.currentState?.open(e.localPosition);
          },
          child: SelectionArea(
            // The menu around it has more.
            contextMenuBuilder: (_, _) => const SizedBox.shrink(),
            onSelectionChanged: (now) => _selected = now?.plainText ?? '',
            child: Scrollbar(
              controller: _scroll,
              notificationPredicate: (n) => n.metrics.axis == Axis.vertical,
              child: !sideways
                  ? view
                  : Scrollbar(
                      controller: _side,
                      notificationPredicate: (n) => n.metrics.axis == Axis.horizontal,
                      child: ScrollConfiguration(
                        behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                        child: LayoutBuilder(
                          builder: (context, box) => SingleChildScrollView(
                            controller: _side,
                            scrollDirection: Axis.horizontal,
                            child: SizedBox(
                              width: max(box.maxWidth, gutter + 8 + (lines!.columns + 4) * _Guides.char + 16),
                              child: view,
                            ),
                          ),
                        ),
                      ),
                    ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final info = widget.info, bytes = widget.data.bytes;
    Widget framed(List<Widget> tools, List<Widget> body) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (tools.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 3, 5, 3),
            child: Row(children: tools),
          ),
        if (tools.isNotEmpty) Divider(height: 1, thickness: 1, color: p.line),
        ...body,
      ],
    );
    if (bytes.isEmpty) {
      return framed(const [], [
        Expanded(
          child: Center(
            child: Text(
              widget.data.problem.isNotEmpty
                  ? widget.data.problem
                  : widget.running
                  ? t.waiting
                  : t.noBody,
              style: TextStyle(color: p.faint),
            ),
          ),
        ),
      ]);
    }
    final notes = [
      if (widget.data.encoding.isNotEmpty) t.encoded(widget.data.encoding),
      if (info.truncated == 'limit') t.cutLimit(formatSize(info.stored), formatSize(info.size)),
      if (info.truncated == 'queue') t.cutQueue,
      if (info.truncated == 'import') t.notInFile,
      if (bytes.length >= (widget.running ? liveLimit : shownLimit)) t.partShown(formatSize(bytes.length)),
    ];
    final mode = _mode;
    final options = _options;
    return framed(
      [
        Expanded(
          child: Segments(
            selected: mode,
            options: [
              for (final m in options)
                (
                  m,
                  switch (m) {
                    _Mode.query => 'GraphQL',
                    _Mode.formatted => t.formatted,
                    _Mode.table => t.table,
                    _Mode.text => t.text,
                    _Mode.hex => t.hex,
                  },
                ),
            ],
            onSelect: (m) => setState(() {
              _chosen = m;
              _anchor = 0;
              _picked = null;
              _folded.clear();
              _visible = null;
              _search();
            }),
          ),
        ),
        if (_message && mode == _Mode.formatted)
          if (_types.isNotEmpty)
            ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 140),
              child: Choice(
                tooltip: t.protoType,
                value: _type,
                options: [('', t.protoNumbers), ..._typeNames],
                onChoose: _choose,
              ),
            )
          else if (widget.onProtos != null && (widget.protos?.schema.isEmpty ?? false))
            IconButton(
              tooltip: t.addProtos,
              icon: const Icon(CupertinoIcons.tag, size: 15),
              onPressed: widget.onProtos,
            ),
        if (_json != null)
          IconButton(
            tooltip: t.choosePath,
            style: _choosing ? IconButton.styleFrom(backgroundColor: p.raised) : null,
            icon: const Icon(CupertinoIcons.line_horizontal_3_decrease, size: 16),
            onPressed: () => _choosePath(!_choosing),
          ),
        // An image has no text to copy.
        if (_lines != null && (mode == _Mode.text || _form == null) && mode != _Mode.hex)
          IconButton(
            tooltip: t.findInBody,
            style: _finding ? IconButton.styleFrom(backgroundColor: p.raised) : null,
            icon: const Icon(CupertinoIcons.search),
            onPressed: () => _find(!_finding),
          ),
        if (_lines != null && (mode == _Mode.text || _form == null) && mode != _Mode.hex)
          IconButton(
            tooltip: t.wrapLines,
            isSelected: widget.wrap.value,
            icon: Icon(CupertinoIcons.arrow_turn_down_left, size: 15, color: widget.wrap.value ? p.accent : p.faint),
            onPressed: () => widget.wrap.value = !widget.wrap.value,
          ),
        if (mode != _Mode.formatted || _body?.pretty != null || _form != null) CopyButton(_shown),
        if (widget.onSave != null)
          IconButton(
            tooltip: t.saveAs,
            icon: const Icon(CupertinoIcons.arrow_down_to_line, size: 15),
            onPressed: widget.onSave,
          ),
      ],
      [
        if (_choosing && _json != null) _chooser(t, p),
        if (_finding && _lines != null && mode != _Mode.hex) _finder(t, p),
        for (final n in notes)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(n, style: Type.small.copyWith(color: p.warning)),
          ),
        // Which list it is, if there is more around it.
        if (mode == _Mode.table && _table != null && _table!.path != r'$')
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 4),
            child: Text(
              _within(_part == null ? '' : _path.text.trim(), _table!.path),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.mono.copyWith(color: p.faint),
            ),
          ),
        Expanded(
          child: _reading != null && _body == null || mode == _Mode.table && _table == null
              ? const SizedBox()
              : mode == _Mode.table
              ? JsonTableView(_table!, key: _tableKey, char: _Guides.char, onShow: _showFormatted)
              : mode == _Mode.formatted && _form != null
              ? FieldTable([
                  for (final f in _form!) (f.name, f.file == null ? f.value : t.fileField(f.file!, formatSize(f.size))),
                ])
              : mode == _Mode.formatted && _body?.pretty == null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Image.memory(
                      bytes,
                      fit: BoxFit.scaleDown,
                      gaplessPlayback: true,
                      errorBuilder: (_, _, _) => Text(t.noBody),
                    ),
                  ),
                )
              : mode == _Mode.hex
              ? _hex()
              : _list(mode, gutter: _gutter),
        ),
      ],
    );
  }
}

/// The line between the numbers and the text.
class _Edge extends CustomPainter {
  const _Edge(this.at, this.color);

  final double at;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) =>
      canvas.drawRect(Rect.fromLTWH(at - 1, 0, 1, size.height), Paint()..color = color);

  @override
  bool shouldRepaint(_Edge old) => old.at != at || old.color != color;
}

/// Lines between the groups of bytes.
class _Groups extends CustomPainter {
  const _Groups(this.count, this.color);

  final int count;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..color = color;
    for (var i = 1; i <= count; i++) {
      canvas.drawRect(Rect.fromLTWH(((i * 13 - 1) * _Guides.char).roundToDouble(), 0, 1, size.height), pen);
    }
  }

  @override
  bool shouldRepaint(_Groups old) => old.count != count || old.color != color;
}

/// Lines that lead from an opening bracket down to its closing one.
class _Guides extends CustomPainter {
  const _Guides(this.levels, this.color);

  final int levels;
  final Color color;

  /// The width of one character.
  static final char = () {
    final painter = TextPainter(
      text: TextSpan(text: '0' * 100, style: Type.mono),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = painter.width / 100;
    painter.dispose();
    return width;
  }();

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..color = color;
    for (var i = 0; i < levels; i++) {
      canvas.drawRect(Rect.fromLTWH((i * 2 * char + 1).roundToDouble(), 0, 1, size.height), pen);
    }
  }

  @override
  bool shouldRepaint(_Guides old) => old.levels != levels || old.color != color;
}

/// Names and values in a grid, such as headers or the fields of a form.
class FieldTable extends StatelessWidget {
  const FieldTable(this.rows, {super.key, this.copy});

  final List<(String, String)> rows;

  /// What the button in the head copies, if there is to be one.
  final String Function()? copy;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final side = BorderSide(color: p.line), titles = Type.small.copyWith(color: p.faint);
    Widget cell(Widget child) => Padding(padding: const EdgeInsets.fromLTRB(10, 5, 10, 5), child: child);
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: LayoutBuilder(
        builder: (context, box) {
          final width = (box.maxWidth * .38).clamp(90.0, 220.0);
          Widget row(Widget name, Widget value, {Widget? end, bool head = false}) => DecoratedBox(
            decoration: BoxDecoration(
              color: head ? p.band : null,
              border: Border(left: side, right: side, bottom: side, top: head ? side : BorderSide.none),
            ),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: width, child: cell(name)),
                  VerticalDivider(width: 1, thickness: 1, color: p.line),
                  Expanded(child: cell(value)),
                  ?end,
                ],
              ),
            ),
          );
          return Column(
            children: [
              row(
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(t.ruleName, style: titles),
                ),
                Align(
                  alignment: Alignment.centerLeft,
                  child: Text(t.fieldValue, style: titles),
                ),
                end: copy == null ? null : CopyButton(copy!),
                head: true,
              ),
              Expanded(
                child: SelectionArea(
                  child: ListView.builder(
                    padding: const EdgeInsets.only(bottom: 10),
                    itemCount: rows.length,
                    itemBuilder: (context, i) =>
                        row(Text(rows[i].$1, style: TextStyle(color: p.faint)), Text(rows[i].$2)),
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}
