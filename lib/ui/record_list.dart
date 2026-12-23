import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' hide Summary;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'app_icon.dart';
import 'commands.dart';
import 'context_menu.dart';
import 'memo.dart';
import 'palette.dart';
import 'track.dart';
import 'window.dart';

const _rowHeight = Sizes.row;

/// Which columns there is room for.
enum _Columns { few, most, all }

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

  EngineSession get s => widget.session;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
  }

  @override
  void dispose() {
    _scroll.dispose();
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
    if (top >= pos.pixels && top + _rowHeight <= pos.pixels + view) return;
    final near = top >= pos.pixels - view && top <= pos.pixels + 2 * view;
    final to = !near
        ? top - view / 2
        : top < pos.pixels
        ? top
        : top + _rowHeight - view;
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

  void _select(int index) {
    final row = s.row(index);
    if (row == null) {
      // Far away and not loaded yet.
      _bring(index);
      _setAnchor(index);
      unawaited(s.pickRange(index, index));
      return;
    }
    _setAnchor(index, row.id);
    s.select(row.id, index: index);
    _bring(index);
  }

  void _tap(int index, Summary r) {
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
      _cursor = null;
      _select(index);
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
    if (e.logicalKey == LogicalKeyboardKey.escape) {
      s.picked.length > 1 && s.selected != null ? s.select(s.selected, index: _index) : s.select(null);
      _cursor = _anchor = _anchorId = null;
      return KeyEventResult.handled;
    }
    return KeyEventResult.ignored;
  }

  /// The far end of a range that grows with the arrow keys.
  int? _cursor;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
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
    return ColoredBox(
      color: p.sheet,
      child: Focus(
        focusNode: widget.focus,
        autofocus: true,
        onKeyEvent: _key,
        child: Column(
          children: [
            Expanded(
              child: s.total == 0
                  ? _Empty(session: s)
                  : LayoutBuilder(
                      builder: (context, box) => _table(
                        box.maxWidth > 720
                            ? _Columns.all
                            : box.maxWidth > 440
                            ? _Columns.most
                            : _Columns.few,
                      ),
                    ),
            ),
            _Footer(session: s, toEnd: _follow || s.filter.sort.isNotEmpty || s.total == 0 ? null : _toEnd),
          ],
        ),
      ),
    );
  }

  Widget _table(_Columns columns) => Column(
    children: [
      _Header(session: s, columns: columns),
      Expanded(
        child: ContextMenu(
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
                itemExtent: _rowHeight,
                itemCount: s.total,
                itemBuilder: (context, i) {
                  final r = s.row(i);
                  return r == null
                      ? const SizedBox()
                      : Memo(
                          key: ValueKey(r.id),
                          on: [
                            i,
                            r,
                            columns,
                            s.filter.host.isEmpty,
                            s.picked.contains(r.id),
                            r.id == _clicked,
                            s.pathOf(r.app),
                          ],
                          builder: () => _Row(
                            record: r,
                            appPath: s.pathOf(r.app),
                            columns: columns,
                            showHost: s.filter.host.isEmpty,
                            selected: s.picked.contains(r.id),
                            clicked: r.id == _clicked,
                            onTap: () => _tap(i, r),
                            onMenu: (at) => _openMenu(i, r, at),
                          ),
                        );
                },
              ),
            ),
          ),
        ),
      ),
    ],
  );
}

/// What the list shows, and what can be done with the chosen requests.
class _Footer extends StatelessWidget {
  const _Footer({required this.session, required this.toEnd});

  final EngineSession session;

  /// Null while the list already follows the newest request.
  final VoidCallback? toEnd;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context), ids = s.picked;
    final faint = Type.small.copyWith(color: p.faint);
    Widget action(String label, VoidCallback run) => TextButton(
      style: ButtonStyle(
        textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.bodyMedium!.merge(Type.small)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
        minimumSize: const WidgetStatePropertyAll(Size(0, 24)),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
      onPressed: run,
      child: Text(label),
    );
    final paused = s.status?.paused ?? false;
    return Container(
      height: Sizes.footer,
      padding: const EdgeInsets.only(left: 14, right: 6),
      decoration: BoxDecoration(
        color: p.chrome,
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              [
                if (ids.length > 1) t.chosenCount(ids.length, s.total) else t.requestCount(s.total),
                if (s.searching) t.searching,
                if (paused) t.pausedNow,
              ].join('   '),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.figures.merge(faint),
            ),
          ),
          if (ids.length == 2) action(t.compare, () => unawaited(RequestActions(context, s).compare(ids))),
          if (ids.length > 1 && hasFileDialogs)
            action(t.exportChosen, () => unawaited(RequestActions(context, s).export(ids))),
          if (toEnd != null && ids.length < 2) action(t.toNewest, toEnd!),
        ],
      ),
    );
  }
}

/// Lays out one line of the list, so that headings and rows agree.
class _Cells extends StatelessWidget {
  const _Cells({
    required this.columns,
    required this.status,
    required this.method,
    required this.address,
    required this.type,
    required this.size,
    required this.time,
  });

  final _Columns columns;
  final Widget status, method, address, type, size, time;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      children: [
        SizedBox(width: 68, child: status),
        SizedBox(width: 60, child: method),
        Expanded(child: address),
        if (columns != _Columns.few) ...[
          const SizedBox(width: 12),
          if (columns == _Columns.all) SizedBox(width: 130, child: type),
          SizedBox(
            width: 64,
            child: Align(alignment: Alignment.centerRight, child: size),
          ),
          const SizedBox(width: 16),
          SizedBox(width: columns == _Columns.all ? 170 : 72, child: time),
        ],
      ],
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.session, required this.columns});
  final EngineSession session;
  final _Columns columns;

  /// First the way that is usually wanted, then the other, then the order of
  /// arrival again.
  void _sort(String column, bool down) {
    final f = session.filter, ways = down ? ['-$column', column] : [column, '-$column'];
    final at = ways.indexOf(f.sort);
    session.setFilter(
      f.copyWith(
        sort: at < 0
            ? ways[0]
            : at == 0
            ? ways[1]
            : '',
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    Widget label(String s, String column, {bool down = false}) {
      final sort = session.filter.sort, on = sort == column || sort == '-$column';
      return Semantics(
        button: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: () => _sort(column, down),
            child: SizedBox(
              height: Sizes.header,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      s,
                      style: Type.caption.copyWith(color: on ? p.accent : p.faint),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (on)
                    Icon(
                      sort == column ? CupertinoIcons.chevron_up : CupertinoIcons.chevron_down,
                      size: 9,
                      color: p.accent,
                    ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return Container(
      height: Sizes.header,
      padding: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        color: p.band,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: _Cells(
        columns: columns,
        status: label(t.status, 'status'),
        method: label(t.method, 'method'),
        address: Align(alignment: Alignment.centerLeft, child: label(t.address, 'url')),
        type: label(t.type, 'type'),
        size: label(t.size, 'size', down: true),
        time: Align(
          alignment: columns == _Columns.all ? Alignment.centerLeft : Alignment.centerRight,
          child: Tooltip(message: t.timeHelp, child: label(t.time, 'time', down: true)),
        ),
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({
    required this.record,
    required this.columns,
    required this.appPath,
    required this.showHost,
    required this.selected,
    required this.clicked,
    required this.onTap,
    required this.onMenu,
  });

  final Summary record;
  final String appPath;
  final _Columns columns;
  final bool showHost, selected;

  /// The open menu belongs to this row.
  final bool clicked;
  final VoidCallback onTap;
  final ValueChanged<Offset> onMenu;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), r = widget.record;
    final wide = widget.columns == _Columns.all, selected = widget.selected;
    final color = signalColor(p, status: r.status, failed: r.error.isNotEmpty, done: r.done);
    final (host, path) = splitUrl(r.url);
    final time = Text(
      r.kind == 'event' ? '' : formatTime(r.duration),
      style: Type.small.merge(Type.figures).copyWith(color: p.faint),
      maxLines: 1,
    );
    return Semantics(
      selected: selected,
      button: true,
      child: MouseRegion(
        onEnter: (_) => setState(() => _hovered = true),
        onExit: (_) => setState(() => _hovered = false),
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapDown: (_) => widget.onTap(),
          onSecondaryTapDown: (d) => widget.onMenu(d.globalPosition),
          child: Container(
            margin: const EdgeInsets.symmetric(horizontal: 6),
            decoration: BoxDecoration(
              color: selected
                  ? p.selection
                  : _hovered
                  ? p.hover
                  : null,
              borderRadius: Sizes.radius,
            ),
            foregroundDecoration: widget.clicked
                ? BoxDecoration(
                    borderRadius: Sizes.radius,
                    border: Border.all(color: p.accent),
                  )
                : null,
            child: _Cells(
              columns: widget.columns,
              status: Row(
                children: [
                  Container(
                    width: 7,
                    height: 7,
                    decoration: BoxDecoration(color: color, shape: BoxShape.circle),
                  ),
                  const SizedBox(width: 7),
                  Expanded(
                    child: Text(
                      r.status > 0
                          ? '${r.status}'
                          : r.done && r.error.isNotEmpty
                          ? AppLocalizations.of(context).failed
                          : '',
                      style: Type.figures,
                      maxLines: 1,
                      softWrap: false,
                    ),
                  ),
                ],
              ),
              method: Text(
                r.method,
                style: Type.small.copyWith(color: p.faint),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              address: Row(
                children: [
                  // Requests of other devices have no program.
                  if (r.app.isEmpty)
                    const SizedBox(width: 16)
                  else
                    Tooltip(message: r.app, child: AppIcon(widget.appPath)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text.rich(
                      TextSpan(
                        children: [
                          if (widget.showHost || path.isEmpty)
                            TextSpan(
                              text: host,
                              style: TextStyle(color: p.faint),
                            ),
                          TextSpan(text: path),
                        ],
                      ),
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  if (r.held)
                    Padding(
                      padding: const EdgeInsets.only(right: 4),
                      child: Icon(CupertinoIcons.pause_circle_fill, size: 13, color: p.accent),
                    ),
                  if (r.changed) Icon(CupertinoIcons.slider_horizontal_3, size: 12, color: p.accent),
                  if (r.marked)
                    Padding(
                      padding: const EdgeInsets.only(left: 4),
                      child: Icon(
                        CupertinoIcons.bookmark_fill,
                        size: 12,
                        color: p.warning,
                        semanticLabel: AppLocalizations.of(context).markedOnes,
                      ),
                    ),
                ],
              ),
              type: Text(
                switch (r.kind) {
                  'http' => r.type,
                  'websocket' => 'WebSocket',
                  'event' => '',
                  final kind => kind,
                },
                style: Type.small.copyWith(color: p.faint),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              size: Text(
                r.kind == 'event' ? '' : formatSize(r.size),
                style: Type.small.merge(Type.figures).copyWith(color: p.faint),
                maxLines: 1,
              ),
              time: wide
                  ? Row(
                      children: [
                        Expanded(
                          child: r.kind == 'event'
                              ? const SizedBox()
                              : Track(wait: r.firstByte, total: r.duration, color: color, running: !r.done),
                        ),
                        SizedBox(
                          width: 70,
                          child: Align(alignment: Alignment.centerRight, child: time),
                        ),
                      ],
                    )
                  : Align(alignment: Alignment.centerRight, child: time),
            ),
          ),
        ),
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.session});
  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final filtered = session.filter.isActive;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              !filtered
                  ? t.emptyTitle
                  : session.searching
                  ? t.searching
                  : t.noMatch,
              style: Type.heading,
            ),
            const SizedBox(height: 8),
            if (filtered)
              TextButton(onPressed: session.resetFilter, child: Text(t.resetFilter))
            else
              SelectableText(
                session.status?.systemProxy == 'on' ? t.emptyCapturing : t.emptyHelp(session.status?.address ?? ''),
                textAlign: TextAlign.center,
                style: TextStyle(color: Palette.of(context).faint),
              ),
          ],
        ),
      ),
    );
  }
}
