import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' hide Summary;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollCacheExtent;
import 'package:flutter/services.dart';

import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../engine/timeline.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'app_icon.dart';
import 'commands.dart';
import 'context_menu.dart';
import 'memo.dart';
import 'method_tag.dart';
import 'palette.dart';
import 'timeline_bar.dart';

const _rowHeight = Sizes.row;

/// Above the first row and below the last one.
const _margin = 4.0;

class RecordList extends StatefulWidget {
  const RecordList({super.key, required this.session, required this.focus});

  final EngineSession session;
  final FocusNode focus;

  @override
  State<RecordList> createState() => _RecordListState();
}

class _RecordListState extends State<RecordList> {
  final _scroll = ScrollController();
  final _menu = GlobalKey<ContextMenuState>();
  int _total = 0;
  late int _reveal = widget.session.reveal;
  bool _follow = true; // stay at the newest request
  int? _anchor, _anchorId; // where a range of chosen rows starts
  late Filter _filter = widget.session.filter;
  int? _clicked; // the row under the open menu

  /// The time that the rows on screen took.
  final _axis = ValueNotifier(Timeline.of(const []));

  EngineSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _axis.dispose();
    super.dispose();
  }

  void _scrolled() {
    final pos = _scroll.position, follow = pos.pixels >= pos.maxScrollExtent - _rowHeight;
    if (follow != _follow) setState(() => _follow = follow);
    _report();
  }

  void _report() {
    if (!_scroll.hasClients || !_scroll.position.hasViewportDimension) return;
    final first = max(0, _scroll.offset ~/ _rowHeight - 5);
    s.show(first, first + _scroll.position.viewportDimension ~/ _rowHeight + 10);
    _measure();
  }

  /// Fits the axis to the rows on screen.
  void _measure() {
    if (!mounted || !_scroll.hasClients || !_scroll.position.hasViewportDimension) return;
    final from = _scroll.offset - _margin, to = from + _scroll.position.viewportDimension;
    _axis.value = Timeline.of([
      for (var i = max(0, from ~/ _rowHeight); i < s.total && i * _rowHeight < to; i++) ?s.row(i),
    ]);
  }

  void _afterLayout() {
    if (!mounted || !_scroll.hasClients) return;
    // The newest request is last only in the order of arrival.
    if (_follow && s.filter.sort.isEmpty) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    _report();
  }

  void _toEnd() {
    _follow = true;
    _afterLayout();
  }

  /// Scrolls no further than needed, but shows a far row in the middle.
  void _bring(int index) {
    if (!_scroll.hasClients) return;
    final pos = _scroll.position, view = pos.viewportDimension, top = index * _rowHeight;
    if (top >= pos.pixels && top + _rowHeight + 2 * _margin <= pos.pixels + view) return;
    final near = top >= pos.pixels - view && top <= pos.pixels + 2 * view;
    final to = !near
        ? top - view / 2
        : top < pos.pixels
        ? top
        : top + _rowHeight + 2 * _margin - view;
    _scroll.jumpTo(to.clamp(0, max(pos.maxScrollExtent, 0)));
  }

  int? get _index {
    final i = s.selectedIndex;
    return i != null && i < s.total ? i : null;
  }

  void _setAnchor(int index, [int? id]) {
    _anchor = index;
    _anchorId = id ?? s.row(index)?.id;
  }

  /// In a sorted list the row may have moved since it was chosen.
  int? get _rangeStart => (_anchorId == null ? null : s.indexOf(_anchorId!)) ?? _anchor ?? _index;

  void _select(int index, {bool open = false}) {
    final row = s.row(index);
    if (row == null) {
      // Far away and not loaded yet.
      _bring(index);
      _setAnchor(index);
      unawaited(s.pickRange(index, index));
      return;
    }
    _setAnchor(index, row.id);
    s.select(row.id, index: index, open: open);
    _bring(index);
  }

  /// The last plain click: when, and on which request.
  (Duration, int)? _click;

  /// As long as systems usually wait for the second click. A recognizer for
  /// double clicks would hold back the first one for as long.
  static const _double = Duration(milliseconds: 500);

  void _tap(int index, Summary r, [Duration? at]) {
    final last = _click;
    _click = null;
    widget.focus.requestFocus();
    final keys = HardwareKeyboard.instance;
    final add = defaultTargetPlatform == TargetPlatform.macOS ? keys.isMetaPressed : keys.isControlPressed;
    if (keys.isShiftPressed && _rangeStart != null) {
      final from = _rangeStart!;
      if (_anchor == null) _setAnchor(from, s.selected);
      _cursor = index;
      unawaited(s.pickRange(from, index));
    } else if (add) {
      s.toggle(r.id, index);
      _setAnchor(index, r.id);
      _cursor = null;
    } else {
      final second = at != null && last != null && last.$2 == r.id && at - last.$1 < _double;
      if (at != null && !second) _click = (at, r.id);
      _cursor = null;
      _select(index, open: second);
    }
  }

  void _openMenu(int index, Summary r, Offset global) {
    widget.focus.requestFocus();
    setState(() => _clicked = r.id);
    final box = _menu.currentContext!.findRenderObject()! as RenderBox;
    _menuFor = r;
    _menu.currentState!.open(box.globalToLocal(global));
  }

  Summary? _menuFor;

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    switch (Command.of(e)) {
      case Command.copyUrl:
        unawaited(RequestActions(context, s).copyUrls(s.picked));
        return KeyEventResult.handled;
      case Command.selectAll:
        if (s.total > 0) unawaited(s.pickRange(0, s.total - 1));
        return KeyEventResult.handled;
      default:
        break;
    }
    if (HardwareKeyboard.instance.isMetaPressed || HardwareKeyboard.instance.isControlPressed) {
      return KeyEventResult.ignored;
    }
    final page = _scroll.hasClients ? max(1, _scroll.position.viewportDimension ~/ _rowHeight - 1) : 1;
    final last = s.total - 1, at = _cursor ?? _index;
    // Without a selection, start with what is on screen.
    final top = _scroll.hasClients ? (_scroll.offset / _rowHeight).ceil() : 0;
    final to = switch (e.logicalKey) {
      LogicalKeyboardKey.arrowDown => at == null ? top : at + 1,
      LogicalKeyboardKey.arrowUp => at == null ? top + page - 1 : at - 1,
      LogicalKeyboardKey.pageDown => (at ?? top) + page,
      LogicalKeyboardKey.pageUp => (at ?? top) - page,
      LogicalKeyboardKey.home => 0,
      LogicalKeyboardKey.end => last,
      _ => null,
    };
    if (to != null) {
      if (last < 0) return KeyEventResult.handled;
      final index = to.clamp(0, last);
      if (HardwareKeyboard.instance.isShiftPressed && at != null) {
        final from = _rangeStart ?? at;
        if (_anchor == null) _setAnchor(at, s.selected);
        _cursor = index;
        _bring(index);
        unawaited(s.pickRange(from, index));
      } else if (index != at || s.picked.length > 1) {
        _cursor = null;
        _select(index);
      }
      return KeyEventResult.handled;
    }
    if ((e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter) &&
        s.selected != null) {
      s.select(s.selected, index: _index, open: true);
      return KeyEventResult.handled;
    }
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      if (s.picked.length > 1 && s.selected != null) {
        s.select(s.selected, index: _index);
      } else if (s.detail != null) {
        s.closeDetail();
      } else {
        s.select(null);
      }
      _cursor = _anchor = _anchorId = null;
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The far end of a range that grows with the arrow keys.
  int? _cursor;

  @override
  Widget build(BuildContext context) {
    if (s.filter != _filter) {
      final sorted = s.filter.sort != _filter.sort;
      _filter = s.filter;
      _cursor = _anchor = _anchorId = null;
      if (sorted && s.selected == null) {
        // What the user sorted for is at the top.
        _follow = s.filter.sort.isEmpty;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && _scroll.hasClients) _scroll.jumpTo(_follow ? _scroll.position.maxScrollExtent : 0);
        });
      }
    }
    if (s.total == 0) _follow = true;
    // Rows may have changed in place.
    WidgetsBinding.instance.addPostFrameCallback((_) => _measure());
    if (s.total != _total || s.reveal != _reveal) {
      final reveal = s.reveal != _reveal && s.selected != null;
      // The place of the row arrives after the wish to see it.
      if (!reveal || _index != null) _reveal = s.reveal;
      _total = s.total;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _afterLayout();
        if (mounted && reveal && _index != null) _bring(_index!);
      });
    }
    return Focus(
      focusNode: widget.focus,
      autofocus: true,
      onKeyEvent: _key,
      child: s.total == 0
          ? _Empty(session: s)
          : Stack(
              fit: StackFit.expand,
              children: [
                LayoutBuilder(
                  builder: (_, box) {
                    final columns = _columnsFor(box.maxWidth), numbers = _Width.id(s.count);
                    return Column(
                      children: [
                        _Titles(
                          numbers: numbers,
                          columns: columns,
                          sort: s.filter.sort,
                          onSort: (by) => s.setFilter(s.filter.copyWith(sort: by)),
                        ),
                        Expanded(child: _rows(columns, numbers)),
                      ],
                    );
                  },
                ),
                if (!_follow && s.filter.sort.isEmpty)
                  Positioned(
                    bottom: 10,
                    left: 0,
                    right: 0,
                    child: Center(
                      child: TextButton.icon(
                        style: ButtonStyle(side: WidgetStatePropertyAll(BorderSide(color: Palette.of(context).edge))),
                        icon: const Icon(CupertinoIcons.arrow_down, size: 12),
                        label: Text(AppLocalizations.of(context).toNewest),
                        onPressed: _toEnd,
                      ),
                    ),
                  ),
              ],
            ),
    );
  }

  Widget _rows(_Columns columns, double numbers) => ContextMenu(
    key: _menu,
    byClick: false,
    onClose: () => setState(() => _clicked = null),
    items: () {
      final r = _menuFor!;
      return requestMenu(context, s, r, s.picked.contains(r.id) ? s.picked : {r.id});
    },
    child: Scrollbar(
      controller: _scroll,
      child: NotificationListener<ScrollMetricsNotification>(
        onNotification: (_) {
          WidgetsBinding.instance.addPostFrameCallback((_) => _afterLayout());
          return false;
        },
        child: ListView.builder(
          controller: _scroll,
          padding: const EdgeInsets.all(_margin),
          itemExtent: _rowHeight,
          // By default a jump builds about as many rows out of sight as in it.
          scrollCacheExtent: const ScrollCacheExtent.pixels(2 * _rowHeight),
          itemCount: s.total,
          itemBuilder: (context, i) {
            final r = s.row(i);
            if (r == null) return const SizedBox();
            bool chosen(int i) => i >= 0 && i < s.total && s.picked.contains(s.row(i)?.id);
            final selected = chosen(i), above = selected && chosen(i - 1), below = selected && chosen(i + 1);
            return Memo(
              key: ValueKey(r.id),
              on: [i, r, selected, above, below, r.id == _clicked, s.pathOf(r.app), columns, numbers],
              builder: () => _Row(
                record: r,
                columns: columns,
                numbers: numbers,
                axis: _axis,
                appPath: s.pathOf(r.app),
                selected: selected,
                above: above,
                below: below,
                clicked: r.id == _clicked,
                onTap: ([at]) => _tap(i, r, at),
                onMenu: (at) => _openMenu(i, r, at),
              ),
            );
          },
        ),
      ),
    ),
  );
}

/// How much a row shows beside the address and the time, each with all before it:
/// the icon of the program, the number and the size, the program's name, the address of the server,
/// and when it ran.
enum _Columns {
  few(0),
  size(460),
  app(680),
  server(880),
  timeline(1060);

  const _Columns(this.from);

  /// The least width of the list.
  final double from;

  bool has(_Columns other) => index >= other.index;
}

_Columns _columnsFor(double width) => _Columns.values.lastWhere((c) => width >= c.from);

/// The widths that the titles share with the rows. Those at the end include
/// the space before them.
abstract final class _Width {
  static const start = 9.0, end = 10.0, gap = 16.0;
  static const method = MethodTag.width + 10, icon = 24.0, status = 44.0;
  static const app = 130.0, appIcon = 30.0, server = 130.0, size = 76.0, time = 80.0, timeline = 190.0;

  /// The numbers up to [last] with some space behind them.
  static double id(int last) => max(46, ('$last'.length * _digit + 12).ceilToDouble());

  static final _digit = () {
    final painter = TextPainter(
      text: TextSpan(text: '0' * 10, style: Type.small.merge(Type.figures)),
      textDirection: TextDirection.ltr,
    )..layout();
    final width = painter.width / 10;
    painter.dispose();
    return width;
  }();
}

/// Names the columns. A click sorts by one, the next turns the order round,
/// and the third goes back to the order of arrival.
class _Titles extends StatelessWidget {
  const _Titles({required this.columns, required this.numbers, required this.sort, required this.onSort});

  final _Columns columns;

  /// The width of the first column.
  final double numbers;
  final String sort;
  final ValueChanged<String> onSort;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    Widget title(String name, String column, {double? width, bool end = false, bool figure = false}) {
      final on = sort == column || sort == '-$column';
      // The largest and the newest are what one looks for.
      final first = figure || column == 'id' ? '-$column' : column;
      final second = first == column ? '-$column' : column;
      final cell = Semantics(
        button: true,
        child: InkWell(
          onTap: () => onSort(
            sort == first
                ? column == 'id'
                      ? ''
                      : second
                : sort == second
                ? ''
                : first,
          ),
          hoverColor: p.hover,
          mouseCursor: SystemMouseCursors.basic,
          child: Padding(
            padding: EdgeInsets.only(left: end ? _Width.gap : 0),
            child: Row(
              mainAxisAlignment: figure ? MainAxisAlignment.end : MainAxisAlignment.start,
              children: [
                Flexible(
                  child: Text(
                    name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.small.copyWith(color: on ? p.ink : p.faint),
                  ),
                ),
                if (on)
                  Icon(sort == column ? CupertinoIcons.arrow_up : CupertinoIcons.arrow_down, size: 9, color: p.ink),
              ],
            ),
          ),
        ),
      );
      return width == null ? Expanded(child: cell) : SizedBox(width: width, child: cell);
    }

    return Container(
      height: 24,
      padding: const EdgeInsets.only(left: _margin + _Width.start, right: _margin + _Width.end),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Material(
        type: MaterialType.transparency,
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (columns.has(_Columns.size)) title('#', 'id', width: numbers),
            title(t.method, 'method', width: _Width.method),
            const SizedBox(width: _Width.icon),
            title(t.status, 'status', width: _Width.status),
            title('URL', 'url'),
            if (columns.has(_Columns.app)) ...[
              title(t.fieldApp, 'app', width: _Width.app, end: true),
            ] else
              // Only the icon has room.
              const SizedBox(width: _Width.appIcon),
            if (columns.has(_Columns.server)) title(t.serverIp, 'server', width: _Width.server, end: true),
            if (columns.has(_Columns.size)) title(t.size, 'size', width: _Width.size, end: true, figure: true),
            title(t.time, 'time', width: _Width.time, end: true, figure: true),
            if (columns.has(_Columns.timeline))
              Container(
                width: _Width.timeline,
                padding: const EdgeInsets.only(left: _Width.gap),
                alignment: Alignment.centerLeft,
                child: Tooltip(
                  message: t.timelineHelp,
                  child: Text(t.timeline, maxLines: 1, style: Type.small.copyWith(color: p.faint)),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// What came back: the format, or the kind of stream. Null if there is nothing
/// to tell.
Widget? _format(Summary r, Color color) {
  Widget icon(IconData i) => Icon(i, size: 14, color: color);
  Widget word(String text) => Text(text, style: Type.tag.copyWith(color: color));
  if (r.kind == 'websocket') return icon(CupertinoIcons.arrow_right_arrow_left);
  if (r.type.isEmpty) return null;
  return switch (formatOf(r.type)) {
    'json' => word('{ }'),
    'html' => icon(CupertinoIcons.chevron_left_slash_chevron_right),
    'xml' => icon(CupertinoIcons.list_bullet_indent),
    'js' => word('JS'),
    'image' => icon(CupertinoIcons.photo),
    'media' => icon(CupertinoIcons.play_rectangle),
    'text' => icon(CupertinoIcons.doc_text),
    'binary' => icon(CupertinoIcons.archivebox),
    _ => icon(CupertinoIcons.dot_radiowaves_left_right),
  };
}

/// The address without its port.
String _address(String server) => hostWithoutPort(server).replaceAll(RegExp(r'[\[\]]'), '');

class _Row extends StatefulWidget {
  const _Row({
    required this.record,
    required this.columns,
    required this.numbers,
    required this.axis,
    required this.appPath,
    required this.selected,
    required this.above,
    required this.below,
    required this.clicked,
    required this.onTap,
    required this.onMenu,
  });

  final Summary record;
  final _Columns columns;
  final double numbers;
  final ValueNotifier<Timeline> axis;
  final String appPath;
  final bool selected;

  /// The next row on that side is chosen as well, so the two are joined.
  final bool above, below;

  /// The open menu belongs to this row.
  final bool clicked;

  /// With the time of the click, if it was one.
  final void Function([Duration? at]) onTap;
  final ValueChanged<Offset> onMenu;

  @override
  State<_Row> createState() => _RowState();
}

/// Enough of a text for a hint.
String _brief(String text) => text.length > 200 ? '${text.characters.take(200)}…' : text;

class _RowState extends State<_Row> {
  bool _hovered = false;
  Duration? _pressed;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), t = AppLocalizations.of(context), r = widget.record, selected = widget.selected;
    final (host, path) = splitUrl(r.url);
    final query = path.indexOf('?');
    final failed = r.error.isNotEmpty, bad = failed || r.status >= 400 || r.grpc > 0 || r.fault.isNotEmpty;
    final wrong = r.grpc > 0
        ? 'gRPC ${grpcName(r.grpc)}'
        : r.fault.isEmpty
        ? ''
        : r.fault == 'partial'
        ? t.partlyFailed
        : t.failed;
    // An answer with some of the data is a warning, unless HTTP failed, too.
    final partly = r.fault == 'partial' && !failed && r.status < 500;
    final faint = Type.small.copyWith(color: selected ? p.faintOnSelection : p.faint);
    final status = Type.small
        .merge(bad ? Type.strong : null)
        .merge(Type.figures)
        .copyWith(
          color: selected
              ? p.onSelection
              : bad
              ? partly
                    ? p.warning
                    : signalColor(p, status: r.status, failed: failed || wrong.isNotEmpty)
              : p.faint,
        );
    final format = _format(r, faint.color!);
    final event = r.kind == 'event', broad = widget.columns.has(_Columns.app);
    final time = r.done ? formatTime(r.duration) : t.receiving;
    final timeStyle = r.done ? faint.merge(Type.figures) : faint.copyWith(color: selected ? p.onSelection : p.accent);
    Widget column(double width, String text, {bool figure = false, TextStyle? style}) => Container(
      width: width,
      padding: const EdgeInsets.only(left: _Width.gap),
      alignment: figure ? Alignment.centerRight : Alignment.centerLeft,
      child: Text(
        text,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style ?? (figure ? faint.merge(Type.figures) : faint),
      ),
    );
    Widget sign(IconData icon) => Padding(
      padding: const EdgeInsets.only(left: 4),
      child: Icon(icon, size: 12, color: selected ? p.onSelection : p.faint),
    );
    final address = Text.rich(
      TextSpan(
        style: TextStyle(color: selected ? p.onSelection : p.ink),
        children: [
          TextSpan(
            text: r.url.substring(0, r.url.indexOf('://') + (r.url.contains('://') ? 3 : 1)),
            style: TextStyle(color: faint.color),
          ),
          TextSpan(text: host + (query < 0 ? path : path.substring(0, query))),
          if (query >= 0)
            TextSpan(
              text: path.substring(query),
              style: TextStyle(color: faint.color),
            ),
        ],
      ),
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
    );
    return Semantics(
      selected: selected,
      button: true,
      // One node instead of one for each cell, which took a fifth of the time
      // of a jump and had to be read piece by piece.
      excludeSemantics: true,
      label: [
        r.method,
        if (failed) t.failed else if (wrong.isNotEmpty) wrong else if (r.status > 0) '${r.status}',
        r.url,
        r.op,
        r.app,
        if (!event) ...[formatSize(r.size), time],
        if (r.changed) t.stateChanged,
        if (r.marked) t.markedOnes,
      ].where((w) => w.isNotEmpty).join(', '),
      onTap: () => widget.onTap(),
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: Listener(
          onPointerDown: (e) => _pressed = e.timeStamp,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapDown: (_) => widget.onTap(_pressed),
            onSecondaryTapDown: (d) => widget.onMenu(d.globalPosition),
            child: Container(
              padding: const EdgeInsets.fromLTRB(_Width.start, 0, _Width.end, 0),
              decoration: BoxDecoration(
                color: selected
                    ? p.selection
                    : _hovered
                    ? p.hover
                    : null,
                borderRadius: BorderRadius.vertical(
                  top: widget.above ? Radius.zero : Sizes.radius.topLeft,
                  bottom: widget.below ? Radius.zero : Sizes.radius.bottomLeft,
                ),
              ),
              foregroundDecoration: widget.clicked
                  ? BoxDecoration(
                      borderRadius: Sizes.radius,
                      border: Border.all(color: p.faint),
                    )
                  : null,
              child: Row(
                children: [
                  if (widget.columns.has(_Columns.size))
                    SizedBox(
                      width: widget.numbers,
                      child: Text('${r.id}', maxLines: 1, style: faint.merge(Type.figures)),
                    ),
                  r.method.isEmpty ? const SizedBox(width: MethodTag.width) : MethodTag(r.method),
                  const SizedBox(width: 10),
                  SizedBox(
                    width: _Width.icon,
                    child: format == null
                        ? null
                        : Align(
                            alignment: Alignment.centerLeft,
                            child: Tooltip(message: r.type.isEmpty ? 'WebSocket' : r.type, child: format),
                          ),
                  ),
                  SizedBox(
                    width: _Width.status,
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: wrong.isNotEmpty && r.status < 400
                          ? Tooltip(
                              message: r.faultText.isEmpty ? wrong : '$wrong\n${_brief(r.faultText)}',
                              child: Icon(CupertinoIcons.exclamationmark_circle, size: 14, color: status.color),
                            )
                          : r.status == 0 && failed && r.done
                          ? Icon(CupertinoIcons.exclamationmark_circle, size: 14, color: status.color)
                          : Text(r.status > 0 ? '${r.status}' : '', style: status),
                    ),
                  ),
                  Expanded(
                    child: r.op.isEmpty
                        ? address
                        : _Asked(r.op, address: address, color: selected ? p.onSelection : p.ink),
                  ),
                  if (r.held) sign(CupertinoIcons.pause_circle_fill),
                  if (r.changed) sign(CupertinoIcons.slider_horizontal_3),
                  if (r.marked) sign(CupertinoIcons.bookmark_fill),
                  // Requests of other devices have no program.
                  Container(
                    width: broad ? _Width.app : _Width.appIcon,
                    padding: const EdgeInsets.only(left: _Width.gap),
                    child: r.app.isEmpty
                        ? null
                        : Row(
                            children: [
                              Tooltip(message: r.app, child: AppIcon(widget.appPath, size: 14)),
                              if (broad) ...[
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(r.app, maxLines: 1, overflow: TextOverflow.ellipsis, style: faint),
                                ),
                              ],
                            ],
                          ),
                  ),
                  if (widget.columns.has(_Columns.server))
                    column(_Width.server, r.via ? t.viaUpstream : _address(r.server), style: faint.merge(Type.figures)),
                  if (widget.columns.has(_Columns.size))
                    column(_Width.size, event ? '' : formatSize(r.size), figure: true),
                  column(_Width.time, event ? '' : time, figure: true, style: timeStyle),
                  if (widget.columns.has(_Columns.timeline))
                    Container(
                      width: _Width.timeline,
                      padding: const EdgeInsets.only(left: _Width.gap),
                      child: TimelineBar(record: r, axis: widget.axis, selected: selected),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The address and what was asked for there. The latter tells requests apart, so
/// it gets the room first, but not all of it.
class _Asked extends StatelessWidget {
  const _Asked(this.op, {required this.address, required this.color});

  final String op;
  final Widget address;
  final Color color;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (_, box) => Row(
      children: [
        Flexible(child: address),
        const SizedBox(width: 10),
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: box.maxWidth * 0.6),
          child: Text(
            op,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Type.strong.copyWith(color: color),
          ),
        ),
      ],
    ),
  );
}

class _Empty extends StatelessWidget {
  const _Empty({required this.session});
  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    if (!session.filter.isActive) return const SizedBox.expand();
    final t = AppLocalizations.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(session.searching ? t.searching : t.noMatch, style: Type.heading),
            const SizedBox(height: 8),
            TextButton(onPressed: session.resetFilter, child: Text(t.resetFilter)),
          ],
        ),
      ),
    );
  }
}
