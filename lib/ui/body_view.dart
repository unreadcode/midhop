import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'commands.dart';
import 'copy_button.dart';
import 'palette.dart';
import 'sheet.dart';

enum _Mode { formatted, text, hex }

class BodyView extends StatefulWidget {
  const BodyView({
    super.key,
    required this.info,
    required this.data,
    required this.header,
    required this.running,
    this.head,
  });

  final BodyInfo info;
  final BodyData data;
  final String header;
  final bool running;

  /// Puts the buttons of this view into the head of a panel. Without it, they
  /// have a line of their own.
  final Widget Function(List<Widget> tools)? head;

  @override
  State<BodyView> createState() => _BodyViewState();
}

class _BodyViewState extends State<BodyView> {
  _Mode? _chosen;
  bool _binary = false;
  TextBody? _body;
  List<FormPart>? _form;
  Uint8List? _reading;

  final _scroll = ScrollController();

  /// The line at the top of the list when its offset is zero. Lines differ in
  /// height, so this is how to go to one far away.
  int _anchor = 0;
  final _folded = <int>{};

  /// The lines on screen, or null while nothing is folded.
  List<int>? _visible;

  bool _finding = false;
  final _query = TextEditingController();
  final _queryFocus = FocusNode();
  List<int> _found = const [];
  int _current = 0;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    _read();
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _scroll.dispose();
    _query.dispose();
    _queryFocus.dispose();
    super.dispose();
  }

  @override
  void didUpdateWidget(BodyView old) {
    super.didUpdateWidget(old);
    if (old.data != widget.data) _read();
  }

  void _read() {
    final bytes = widget.data.bytes;
    _binary = widget.data.encoding.isNotEmpty || looksBinary(bytes);
    _form = widget.data.encoding.isNotEmpty || bytes.isEmpty ? null : parseForm(_contentType, bytes);
    _reading = null;
    if (_binary) {
      _body = null;
    } else if (bytes.length < 200000) {
      _show(TextBody(bytes));
    } else {
      _reading = bytes;
      unawaited(_readAside(bytes));
    }
  }

  /// Reads a long body without holding up the window.
  Future<void> _readAside(Uint8List bytes) async {
    final body = await compute(TextBody.new, bytes);
    if (!mounted || _reading != bytes) return;
    setState(() {
      _reading = null;
      _show(body);
    });
  }

  void _show(TextBody body) {
    _body = body;
    _folded.clear();
    _visible = null;
    _search();
  }

  Lines? get _lines => _mode == _Mode.formatted ? _body?.json : _body?.plain;

  bool _key(KeyEvent e) {
    if (Command.of(e) != Command.findInBody) return false;
    if (_lines == null || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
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
    _goTo(_lines!.at(_found[_current]));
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

  String get _contentType {
    for (final (name, value) in parseHeaders(widget.header)) {
      if (name.toLowerCase() == 'content-type') return value;
    }
    return '';
  }

  bool get _image => RegExp('^image/(png|jpe?g|gif|webp|bmp)', caseSensitive: false).hasMatch(_contentType);

  _Mode get _mode {
    final options = _options;
    return _chosen != null && options.contains(_chosen) ? _chosen! : options.first;
  }

  List<_Mode> get _options => [
    if (_body?.json != null || _form != null || (_image && widget.data.encoding.isEmpty)) _Mode.formatted,
    if (!_binary) _Mode.text,
    _Mode.hex,
  ];

  String _shown() {
    final bytes = widget.data.bytes;
    return switch (_mode) {
      _Mode.formatted when _form != null => [for (final f in _form!) '${f.name}: ${f.file ?? f.value}'].join('\n'),
      _Mode.formatted => _body?.json?.text ?? '',
      _Mode.text => _body?.plain.text ?? '',
      _Mode.hex => [for (var i = 0; i * 16 < bytes.length; i++) hexLine(bytes, i)].join('\n'),
    };
  }

  Widget _line(BuildContext context, int i, _Mode mode) {
    if (mode == _Mode.hex) return Text(hexLine(widget.data.bytes, i), style: Type.mono, maxLines: 1, softWrap: false);
    final p = Palette.of(context), lines = _lines!, text = lines[i];
    final json = mode == _Mode.formatted, close = json ? lines.folds[i] : null, folded = _folded.contains(i);
    final content = !json
        ? Text.rich(TextSpan(children: _marked(p, i, [(null, text)])), style: Type.mono)
        : CustomPaint(
            painter: _Guides((text.length - text.trimLeft().length) ~/ 2, p.line),
            child: Text.rich(
              TextSpan(
                children: [
                  ..._marked(p, i, [
                    for (final (part, text) in jsonParts(text))
                      (
                        switch (part) {
                          JsonPart.name => p.codeName,
                          JsonPart.text => p.codeText,
                          JsonPart.value => p.codeValue,
                          JsonPart.mark => p.faint,
                        },
                        text,
                      ),
                  ]),
                  if (folded)
                    TextSpan(
                      text: ' … ${lines[close!].trimLeft()}',
                      style: TextStyle(color: p.faint),
                    ),
                ],
              ),
              style: Type.mono,
            ),
          );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Numbers are not copied along with the text.
        SelectionContainer.disabled(
          child: SizedBox(
            width: max(3, '${lines.length}'.length) * _Guides.char + 4,
            child: Text(
              '${i + 1}',
              textAlign: TextAlign.right,
              maxLines: 1,
              style: Type.mono.copyWith(color: p.hint),
            ),
          ),
        ),
        SizedBox(
          width: 20,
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
        Expanded(child: content),
      ],
    );
  }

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

  Widget _list(_Mode mode) {
    final count = mode == _Mode.hex ? (widget.data.bytes.length + 15) ~/ 16 : _visible?.length ?? _lines!.length;
    final anchor = min(_anchor, max(0, count - 1));
    Widget line(BuildContext context, int i) => _line(context, mode == _Mode.hex ? i : _visible?[i] ?? i, mode);
    final left = mode == _Mode.hex ? 14.0 : 0.0;
    const center = ValueKey('anchor');
    return SelectionArea(
      child: Scrollbar(
        controller: _scroll,
        child: CustomScrollView(
          key: ValueKey(mode),
          controller: _scroll,
          center: center,
          slivers: [
            SliverPadding(
              padding: EdgeInsets.fromLTRB(left, 8, 16, 0),
              sliver: SliverList.builder(itemCount: anchor, itemBuilder: (c, i) => line(c, anchor - 1 - i)),
            ),
            SliverPadding(
              key: center,
              padding: EdgeInsets.fromLTRB(left, anchor == 0 ? 8 : 0, 16, 12),
              sliver: SliverList.builder(itemCount: count - anchor, itemBuilder: (c, i) => line(c, anchor + i)),
            ),
          ],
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
        widget.head?.call(tools) ??
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 5, 5, 0),
              child: Row(mainAxisAlignment: MainAxisAlignment.end, children: tools),
            ),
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
      if (bytes.length >= (widget.running ? liveLimit : shownLimit)) t.partShown(formatSize(bytes.length)),
    ];
    final mode = _mode;
    final options = _options;
    return framed(
      [
        if (options.length > 1)
          Choice(
            tooltip: t.showAs,
            value: mode,
            options: [
              for (final m in options)
                (
                  m,
                  switch (m) {
                    _Mode.formatted => t.formatted,
                    _Mode.text => t.text,
                    _Mode.hex => t.hex,
                  },
                ),
            ],
            onChoose: (m) => setState(() {
              _chosen = m;
              _anchor = 0;
              _folded.clear();
              _visible = null;
              _search();
            }),
          ),
        // An image has no text to copy.
        if (_lines != null && (mode == _Mode.text || _form == null) && mode != _Mode.hex)
          IconButton(
            tooltip: t.findInBody,
            style: _finding ? IconButton.styleFrom(backgroundColor: p.raised) : null,
            icon: const Icon(CupertinoIcons.search),
            onPressed: () => _find(!_finding),
          ),
        if (mode != _Mode.formatted || _body?.json != null || _form != null) CopyButton(_shown),
      ],
      [
        if (_finding && _lines != null && mode != _Mode.hex) _finder(t, p),
        for (final n in notes)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
            child: Text(n, style: Type.small.copyWith(color: p.warning)),
          ),
        Expanded(
          child: _reading != null && _body == null
              ? const SizedBox()
              : mode == _Mode.formatted && _form != null
              ? FieldTable([
                  for (final f in _form!) (f.name, f.file == null ? f.value : t.fileField(f.file!, formatSize(f.size))),
                ])
              : mode == _Mode.formatted && _body?.json == null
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
              : _list(mode),
        ),
      ],
    );
  }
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

/// Names and values side by side, such as headers or the fields of a form.
class FieldTable extends StatelessWidget {
  const FieldTable(this.rows, {super.key});

  /// A row without a name is a line of its own.
  final List<(String, String)> rows;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return SelectionArea(
      child: LayoutBuilder(
        builder: (context, box) => ListView.builder(
          itemCount: rows.length,
          itemBuilder: (context, i) {
            final (name, value) = rows[i];
            return Container(
              padding: const EdgeInsets.fromLTRB(12, 5, 12, 5),
              decoration: BoxDecoration(
                border: Border(bottom: BorderSide(color: p.line)),
              ),
              child: name.isEmpty
                  ? Text(value, style: TextStyle(color: p.faint))
                  : Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SizedBox(
                          width: (box.maxWidth * .38).clamp(90, 180),
                          child: Text(name, style: TextStyle(color: p.faint)),
                        ),
                        const SizedBox(width: 12),
                        Expanded(child: Text(value)),
                      ],
                    ),
            );
          },
        ),
      ),
    );
  }
}
