import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/json_path.dart';
import '../engine/json_table.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'context_menu.dart';
import 'palette.dart';
import 'panel.dart';

/// A list of objects, one row for each. Only the cells in sight are built.
class JsonTableView extends StatefulWidget {
  const JsonTableView(this.table, {super.key, required this.char, required this.onShow});

  final JsonTable table;

  /// The width of a character.
  final double char;

  /// Shows what is at a place in the text in the formatted view.
  final ValueChanged<int> onShow;

  @override
  State<JsonTableView> createState() => JsonTableViewState();
}

class JsonTableViewState extends State<JsonTableView> {
  static const _height = Sizes.tab, _narrowest = 40.0, _widest = 320.0, _padding = 8.0;

  final _down = ScrollController(), _side = ScrollController();
  final _focus = FocusNode();

  /// How far down one can scroll. Where that gets less, the offset changes
  /// without a word from the controller.
  final _room = ValueNotifier(0.0);

  /// The first column in sight, and the one behind the last.
  final _range = ValueNotifier((0, 0));
  double _width = 0;
  final _menu = GlobalKey<ContextMenuState>();

  /// Where the columns start, and where the last one ends.
  List<double> _edges = const [];

  /// The sorted column, and the rows in their order unless it is that of the list.
  int? _sorted;
  bool _reversed = false;
  Int32List? _order;

  /// The chosen cell: its place in the order, and its column.
  (int, int)? _picked;

  JsonTable get _table => widget.table;
  int _row(int at) => _order?[at] ?? at;

  /// Long work must not hold up the window.
  bool get _long => _table.text.length > 200000;

  @override
  void initState() {
    super.initState();
    _side.addListener(_look);
    _measure();
  }

  @override
  void didUpdateWidget(JsonTableView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.table == widget.table) return;
    _measure();
    _sorted = _order = _picked = null;
    for (final c in [_down, _side]) {
      if (c.hasClients) c.jumpTo(0);
    }
  }

  @override
  void dispose() {
    _down.dispose();
    _side.dispose();
    _focus.dispose();
    _room.dispose();
    _range.dispose();
    super.dispose();
  }

  /// Characters of East Asia are twice as wide.
  double _wide(String s) =>
      s.codeUnits.fold(0, (sum, c) => sum + (c >= 0x1100 ? 2 : 1)) * widget.char + 2 * _padding + 1;

  /// As wide as the names, with room for the arrow, and the first rows need.
  void _measure() {
    var at = 0.0;
    final rows = min(_table.length, 100);
    _edges = [
      0,
      for (final (i, column) in _table.columns.indexed)
        at += [
          _wide(column.title) + 12,
          // Among very many columns, all rows would take long.
          for (var row = 0; row < (_table.columns.length > 1000 ? 5 : rows); row++)
            if (_table.cell(row, i) case final cell?) _wide(_table.shown(cell)),
        ].reduce(max).clamp(_narrowest, _widest).ceilToDouble(),
    ];
  }

  void _resize(int column, double by) => setState(() {
    final width = _edges[column + 1] - _edges[column];
    final change = max(_narrowest, width + by) - width;
    _edges = [for (final (i, edge) in _edges.indexed) i > column ? edge + change : edge];
  });

  Future<void> _sort(int column) async {
    final table = _table;
    final (int? sorted, reversed) = _sorted != column
        ? (column, false)
        : _reversed
        ? (null, false)
        : (column, true);
    setState(() {
      _sorted = sorted;
      _reversed = reversed;
      if (sorted == null) _order = _picked = null;
    });
    if (sorted == null) return;
    final order = _long ? await compute(_sortedRows, (table, column, reversed)) : table.sorted(column, down: reversed);
    // Meanwhile another click may have asked for something else.
    if (!mounted || _table != table || _sorted != column || _reversed != reversed) return;
    setState(() {
      _order = order;
      _picked = null; // another element is there now
    });
  }

  static Int32List _sortedRows((JsonTable, int, bool) q) => q.$1.sorted(q.$2, down: q.$3);

  static String _csv((JsonTable, Int32List?) q) => q.$1.csv(q.$2);

  /// All of it, in the order on screen.
  FutureOr<String> csv() => _long ? compute(_csv, (_table, _order)) : _table.csv(_order);

  static void _copy(String text) => unawaited(Clipboard.setData(ClipboardData(text: text)));

  void _copyValue() {
    final (at, column) = _picked!;
    if (_table.cell(_row(at), column) case final cell?) _copy(plainValue(_table.valueOf(cell)));
  }

  void _look() {
    final offset = _side.hasClients ? _side.offset : 0.0, first = _columnAt(offset);
    var end = first;
    while (end < _table.columns.length && _edges[end] < offset + _width) {
      end++;
    }
    _range.value = (first, end);
  }

  /// The last column that starts at or before [x].
  int _columnAt(double x) {
    var low = 0, high = _table.columns.length - 1;
    while (low < high) {
      final middle = (low + high + 1) ~/ 2;
      _edges[middle] <= x ? low = middle : high = middle - 1;
    }
    return low;
  }

  /// [e] is in the rows, which are as wide as all columns.
  void _press(PointerDownEvent e) {
    _focus.requestFocus();
    final x = e.localPosition.dx, at = (e.localPosition.dy + _down.offset) ~/ _height;
    setState(() => _picked = at < _table.length && x < _edges.last ? (at, _columnAt(x)) : null);
    // The menu also spans the titles.
    if (e.buttons == kSecondaryButton) {
      _menu.currentState?.open(e.localPosition + Offset(-_side.offset, Sizes.control));
    }
  }

  List<Widget> _menuItems() {
    final t = AppLocalizations.of(context), picked = _picked;
    Widget item(String label, VoidCallback run) => MenuItemButton(onPressed: run, child: Text(label));
    return [
      if (picked case (final at, final column)) ...[
        if (_table.cell(_row(at), column) != null) item(t.copyValue, _copyValue),
        item(t.copyRow, () => _copy(_table.rowText(_row(at)))),
      ],
      item(t.copyTable, () async => _copy(await csv())),
      if (picked case (final at, final column))
        item(t.inFormatted, () => widget.onShow(_table.cell(_row(at), column)?.$1 ?? _table.start(_row(at)))),
    ];
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    if (Command.of(e) == Command.copyUrl && _picked != null) {
      _copyValue();
      return KeyEventResult.handled;
    }
    final keys = HardwareKeyboard.instance;
    if (keys.isMetaPressed || keys.isControlPressed || keys.isAltPressed || !_down.hasClients) {
      return KeyEventResult.ignored;
    }
    final page = max(1, _down.position.viewportDimension ~/ _height - 1);
    final step = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => (1, 0),
      LogicalKeyboardKey.arrowUp => (-1, 0),
      LogicalKeyboardKey.arrowRight => (0, 1),
      LogicalKeyboardKey.arrowLeft => (0, -1),
      LogicalKeyboardKey.pageDown => (page, 0),
      LogicalKeyboardKey.pageUp => (-page, 0),
      LogicalKeyboardKey.home => (-_table.length, 0),
      LogicalKeyboardKey.end => (_table.length, 0),
      _ => null,
    };
    if (step == null) return KeyEventResult.ignored;
    // Without a cell, start with what is on screen.
    final (at, column) = switch (_picked) {
      (final at, final column) => (at + step.$1, column + step.$2),
      null => ((_down.offset / _height).ceil(), _columnAt(_side.offset)),
    };
    final to = (at.clamp(0, _table.length - 1), column.clamp(0, _table.columns.length - 1));
    setState(() => _picked = to);
    _bring(_down, to.$1 * _height, (to.$1 + 1) * _height);
    _bring(_side, _edges[to.$2], _edges[to.$2 + 1]);
    return KeyEventResult.handled;
  }

  /// Scrolls no further than needed.
  void _bring(ScrollController c, double from, double to) {
    final at = c.position;
    final offset = from < at.pixels ? from : min(from, max(at.pixels, to - at.viewportDimension));
    if (offset != at.pixels) c.jumpTo(offset.clamp(0, at.maxScrollExtent));
  }

  Widget _cell(Palette p, int at, int column) {
    final cell = _table.cell(_row(at), column), text = cell == null ? '' : _table.shown(cell);
    final picked = _picked == (at, column);
    // A thousand of these can come into sight at once, so they are plain.
    Widget box = cell == null
        ? const SizedBox()
        : Padding(
            padding: const EdgeInsets.fromLTRB(_padding, 2, _padding, 0),
            child: Text(
              text,
              maxLines: 1,
              softWrap: false,
              overflow: TextOverflow.ellipsis,
              style: Type.mono.copyWith(
                color: picked
                    ? p.onSelection
                    : cell.$3 >= 0
                    ? p.faint
                    : _table.text.startsWith('"', cell.$1)
                    ? p.codeText
                    : p.codeValue,
              ),
            ),
          );
    if (picked) box = ColoredBox(color: p.selection, child: box);
    if (cell == null || cell.$3 <= 0 && _wide(text) <= _edges[column + 1] - _edges[column]) return box;
    return Tooltip(message: _table.detail(cell), child: box);
  }

  Widget _title(int column) {
    final p = Palette.of(context), on = _sorted == column, name = _table.columns[column].title;
    final clipped = _wide(name) + 12 > _edges[column + 1] - _edges[column];
    final title = Semantics(
      button: true,
      child: InkWell(
        onTap: () => unawaited(_sort(column)),
        hoverColor: p.hover,
        mouseCursor: SystemMouseCursors.basic,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: _padding),
          decoration: BoxDecoration(
            border: Border(right: BorderSide(color: p.line)),
          ),
          child: Row(
            children: [
              Flexible(
                child: Text(
                  _short(name),
                  maxLines: 1,
                  softWrap: false,
                  overflow: TextOverflow.ellipsis,
                  style: Type.mono.copyWith(color: on ? p.ink : p.faint),
                ),
              ),
              if (on) Icon(_reversed ? CupertinoIcons.arrow_down : CupertinoIcons.arrow_up, size: 9, color: p.ink),
            ],
          ),
        ),
      ),
    );
    return Stack(
      fit: StackFit.expand,
      children: [
        clipped ? Tooltip(message: _short(name), child: title) : title,
        Positioned(right: 0, top: 0, bottom: 0, child: Gutter(onDrag: (by) => _resize(column, by))),
      ],
    );
  }

  static String _short(String name) => name.length <= 300 ? name : '${name.characters.take(300)}…';

  /// The columns in sight side by side.
  Widget _across(Widget Function(int column) child) => ValueListenableBuilder(
    valueListenable: _range,
    builder: (_, range, _) => Stack(
      children: [
        for (var i = range.$1; i < range.$2; i++)
          Positioned(
            key: ValueKey(i),
            left: _edges[i],
            width: _edges[i + 1] - _edges[i],
            top: 0,
            bottom: 0,
            child: child(i),
          ),
      ],
    ),
  );

  /// The places in the list, which stay at the left.
  Widget _numbers() => LayoutBuilder(
    builder: (context, box) => ListenableBuilder(
      listenable: Listenable.merge([_down, _room]),
      builder: (context, _) {
        final p = Palette.of(context), offset = _down.hasClients ? _down.offset : 0.0;
        return Stack(
          children: [
            for (var i = max(0, offset ~/ _height); i < _table.length && i * _height < offset + box.maxHeight; i++)
              Positioned(
                left: 0,
                right: _padding,
                top: i * _height - offset,
                height: _height,
                child: Align(
                  alignment: Alignment.centerRight,
                  child: Text(
                    '${_row(i) + 1}',
                    maxLines: 1,
                    style: Type.mono.copyWith(color: _picked?.$1 == i ? p.ink : p.hint),
                  ),
                ),
              ),
          ],
        );
      },
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), side = BorderSide(color: p.line);
    final gutter = (max(3, '${_table.length}'.length) * widget.char + 2 * _padding).roundToDouble();
    final names = BoxDecoration(
      color: p.band,
      border: Border(bottom: side),
    );
    final rows = ListView.builder(
      controller: _down,
      itemExtent: _height,
      itemCount: _table.length,
      addAutomaticKeepAlives: false,
      itemBuilder: (context, at) => CustomPaint(
        foregroundPainter: _Grid(_edges, p.line),
        child: ColoredBox(
          color: _picked?.$1 == at ? p.hover : Colors.transparent,
          child: _across((column) => _cell(p, at, column)),
        ),
      ),
    );
    Widget bar(ScrollController controller, Axis axis, Widget child) =>
        Scrollbar(controller: controller, notificationPredicate: (n) => n.metrics.axis == axis, child: child);
    final table = LayoutBuilder(
      builder: (context, box) {
        _width = box.maxWidth;
        _look();
        return SingleChildScrollView(
          controller: _side,
          scrollDirection: Axis.horizontal,
          child: SizedBox(
            width: max(box.maxWidth, _edges.last),
            child: Column(
              children: [
                Container(
                  height: Sizes.control,
                  decoration: names,
                  child: Material(type: MaterialType.transparency, child: _across(_title)),
                ),
                Expanded(
                  child: Listener(onPointerDown: _press, child: rows),
                ),
              ],
            ),
          ),
        );
      },
    );
    return Focus(
      focusNode: _focus,
      onKeyEvent: _key,
      child: Row(
        children: [
          SizedBox(
            width: gutter,
            child: Column(
              children: [
                Container(height: Sizes.control, decoration: names),
                Expanded(child: _numbers()),
              ],
            ),
          ),
          Container(width: 1, color: p.line),
          Expanded(
            child: ContextMenu(
              key: _menu,
              byClick: false,
              items: _menuItems,
              child: NotificationListener<ScrollMetricsNotification>(
                onNotification: (n) {
                  n.metrics.axis == Axis.vertical ? _room.value = n.metrics.maxScrollExtent : _look();
                  return false;
                },
                child: bar(
                  _down,
                  Axis.vertical,
                  bar(
                    _side,
                    Axis.horizontal,
                    ScrollConfiguration(
                      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
                      child: table,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// The lines around the cells of a row, drawn at once.
class _Grid extends CustomPainter {
  const _Grid(this.edges, this.color);

  final List<double> edges;
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final pen = Paint()..color = color;
    canvas.drawRect(Rect.fromLTWH(0, size.height - 1, edges.last, 1), pen);
    for (final edge in edges.skip(1)) {
      canvas.drawRect(Rect.fromLTWH(edge - 1, 0, 1, size.height), pen);
    }
  }

  @override
  bool shouldRepaint(_Grid old) => old.edges != edges || old.color != color;
}
