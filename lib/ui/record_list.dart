import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'track.dart';

const _rowHeight = Sizes.row;

class RecordList extends StatefulWidget {
  const RecordList({super.key, required this.session});

  final EngineSession session;

  @override
  State<RecordList> createState() => _RecordListState();
}

class _RecordListState extends State<RecordList> {
  final _scroll = ScrollController();
  final _focus = FocusNode();
  int _total = 0;
  int? _index; // of the selected row
  bool _follow = true; // stay at the newest request

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_scrolled);
  }

  @override
  void dispose() {
    _scroll.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _scrolled() {
    final pos = _scroll.position;
    _follow = pos.pixels >= pos.maxScrollExtent - _rowHeight;
    _report();
  }

  void _report() {
    if (!_scroll.hasClients || !_scroll.position.hasViewportDimension) return;
    final first = max(0, _scroll.offset ~/ _rowHeight - 5);
    widget.session.show(first, first + _scroll.position.viewportDimension ~/ _rowHeight + 10);
  }

  void _afterLayout() {
    if (!mounted || !_scroll.hasClients) return;
    if (_follow) _scroll.jumpTo(_scroll.position.maxScrollExtent);
    _report();
  }

  void _select(int index) {
    final row = widget.session.row(index);
    if (row == null) return;
    _index = index;
    widget.session.select(row.id);
    _focus.requestFocus();
    final top = index * _rowHeight, view = _scroll.position.viewportDimension;
    if (top < _scroll.offset) {
      _scroll.jumpTo(top);
    } else if (top + _rowHeight > _scroll.offset + view) {
      _scroll.jumpTo(top + _rowHeight - view);
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent) return KeyEventResult.ignored;
    final s = widget.session;
    var i = _index ?? -1;
    if (i < 0 || s.row(i)?.id != s.selected) i = -1;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown:
        if (i + 1 < s.total) {
          _select(i + 1);
        }
      case LogicalKeyboardKey.arrowUp:
        if (i > 0) {
          _select(i - 1);
        }
      case LogicalKeyboardKey.escape:
        s.select(null);
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, p = Palette.of(context);
    if (s.total != _total) {
      _total = s.total;
      WidgetsBinding.instance.addPostFrameCallback((_) => _afterLayout());
    }
    if (s.total == 0) {
      return ColoredBox(
        color: p.sheet,
        child: _Empty(session: s),
      );
    }
    return ColoredBox(
      color: p.sheet,
      child: LayoutBuilder(
        builder: (context, box) {
          final wide = box.maxWidth > 720;
          return Column(
            children: [
              _Header(wide: wide),
              Expanded(
                child: Focus(
                  focusNode: _focus,
                  onKeyEvent: _key,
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
                              : _Row(
                                  key: ValueKey(r.id),
                                  record: r,
                                  wide: wide,
                                  showHost: s.filter.host.isEmpty,
                                  selected: r.id == s.selected,
                                  onTap: () => _select(i),
                                );
                        },
                      ),
                    ),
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

/// Lays out one line of the list, so that headings and rows agree.
class _Cells extends StatelessWidget {
  const _Cells({
    required this.wide,
    required this.status,
    required this.method,
    required this.address,
    required this.type,
    required this.size,
    required this.time,
  });

  final bool wide;
  final Widget status, method, address, type, size, time;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      children: [
        SizedBox(width: 68, child: status),
        SizedBox(width: 68, child: method),
        Expanded(child: address),
        const SizedBox(width: 12),
        if (wide) SizedBox(width: 130, child: type),
        SizedBox(
          width: 64,
          child: Align(alignment: Alignment.centerRight, child: size),
        ),
        const SizedBox(width: 16),
        SizedBox(width: wide ? 170 : 72, child: time),
      ],
    ),
  );
}

class _Header extends StatelessWidget {
  const _Header({required this.wide});
  final bool wide;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    Widget label(String s) => Text(s, style: Type.caption.copyWith(color: p.faint), maxLines: 1);
    return Container(
      height: Sizes.header,
      margin: const EdgeInsets.symmetric(horizontal: 6),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: _Cells(
        wide: wide,
        status: label(t.status),
        method: label(t.method),
        address: label(t.address),
        type: label(t.type),
        size: label(t.size),
        time: Align(
          alignment: wide ? Alignment.centerLeft : Alignment.centerRight,
          child: Tooltip(message: t.timeHelp, child: label(t.time)),
        ),
      ),
    );
  }
}

class _Row extends StatefulWidget {
  const _Row({
    super.key,
    required this.record,
    required this.wide,
    required this.showHost,
    required this.selected,
    required this.onTap,
  });

  final Summary record;
  final bool wide, showHost, selected;
  final VoidCallback onTap;

  @override
  State<_Row> createState() => _RowState();
}

class _RowState extends State<_Row> {
  bool _hovered = false;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), r = widget.record;
    final wide = widget.wide, selected = widget.selected;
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
            child: _Cells(
              wide: wide,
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
              address: Text.rich(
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
            Text(filtered ? t.noMatch : t.emptyTitle, style: Type.heading),
            const SizedBox(height: 8),
            if (filtered)
              TextButton(
                onPressed: () => session.setFilter(session.filter.copyWith(query: '', only: '', host: '', app: '')),
                child: Text(t.resetFilter),
              )
            else
              SelectableText(
                t.emptyHelp(session.status?.address ?? ''),
                textAlign: TextAlign.center,
                style: TextStyle(color: Palette.of(context).faint),
              ),
          ],
        ),
      ),
    );
  }
}
