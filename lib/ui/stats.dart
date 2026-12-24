import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/condition.dart';
import '../engine/format.dart';
import '../engine/session.dart';
import '../engine/stats.dart';
import '../l10n/app_localizations.dart';
import 'drafts.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';
import 'windows.dart';

/// Opens the figures of the requests that the filter lets through.
Future<void> showStats(BuildContext context, EngineSession session) => showSheet<void>(
  context,
  kind: 'stats',
  builder: (_) => StatsSheet(session: session),
);

class StatsSheet extends StatefulWidget {
  const StatsSheet({super.key, required this.session});

  final EngineSession session;

  @override
  State<StatsSheet> createState() => _StatsSheetState();
}

enum _Column {
  name(0),
  count(90),
  failed(70),
  received(90),
  sent(90),
  median(90),
  p95(90),
  time(110);

  const _Column(this.width);

  /// The one without a width has the room that is left.
  final double width;

  bool get isTime => index >= median.index;
}

class _StatsSheetState extends State<StatsSheet> {
  late final _feed = StatsFeed(widget.session);
  _Column _sort = _Column.count;
  bool _down = true;

  EngineSession get s => widget.session;

  @override
  void dispose() {
    _feed.dispose();
    super.dispose();
  }

  void _sortBy(_Column c) => setState(() {
    // The largest figures are what one looks for.
    _down = c == _sort ? !_down : c != _Column.name;
    _sort = c;
  });

  List<Stat> _sorted(List<Stat> rows) {
    final names = {for (final r in rows) r: '${r.name}${r.path}'.toLowerCase()};
    int byName(Stat a, Stat b) => names[a]!.compareTo(names[b]!);
    int compare(Stat a, Stat b) => switch (_sort) {
      _Column.name => byName(a, b),
      _Column.count => a.count.compareTo(b.count),
      _Column.failed => a.failed.compareTo(b.failed),
      _Column.received => a.received.compareTo(b.received),
      _Column.sent => a.sent.compareTo(b.sent),
      _Column.median => a.median.compareTo(b.median),
      _Column.p95 => a.p95.compareTo(b.p95),
      _Column.time => a.time.compareTo(b.time),
    };
    return [...rows]..sort((a, b) {
      // Those without a time come last either way.
      if (_sort.isTime && (a.timed == 0) != (b.timed == 0)) return a.timed == 0 ? 1 : -1;
      final by = _down ? compare(b, a) : compare(a, b);
      return by != 0 ? by : byName(a, b);
    });
  }

  static Condition _ofType(String type) => Condition(field: FilterField.type, op: Op.equals, value: type);

  /// The filter has no way to ask for a missing name, or for the root of a host
  /// without all that is below it.
  bool _canChoose(StatsBy by, Stat r) => r.name.isNotEmpty && (by != StatsBy.path || r.path.isNotEmpty);

  bool _chosen(StatsBy by, Stat r) {
    final f = s.filter;
    return _canChoose(by, r) &&
        switch (by) {
          StatsBy.host => f.host == r.name && f.path.isEmpty,
          StatsBy.path => f.host == r.name && f.path == r.path,
          StatsBy.app => f.app == r.name,
          StatsBy.type => f.where.contains(_ofType(r.name)),
        };
  }

  /// Narrows the list to a group. A second click takes that back, as with the
  /// sources.
  void _choose(StatsBy by, Stat r) {
    final f = s.filter, same = _chosen(by, r), name = same ? '' : r.name;
    Drafts.of(s).hide();
    switch (by) {
      case StatsBy.host:
        s.setFilter(f.copyWith(host: name));
      case StatsBy.path:
        s.setFilter(f.copyWith(host: name, path: same ? '' : r.path));
      case StatsBy.app:
        s.setFilter(f.copyWith(app: name));
      case StatsBy.type when same:
        final type = _ofType(r.name);
        s.setConditions([
          for (final c in s.conditions)
            if (c != type) c,
        ]);
      case StatsBy.type:
        s.addCondition(_ofType(r.name));
    }
  }

  Widget _line(Widget Function(_Column) cell) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 14),
    child: Row(
      children: [
        for (final c in _Column.values)
          if (c.width == 0) Expanded(child: cell(c)) else SizedBox(width: c.width, child: cell(c)),
      ],
    ),
  );

  Widget _titles(AppLocalizations t, Palette p) => Container(
    height: 24,
    decoration: BoxDecoration(
      border: Border.symmetric(horizontal: BorderSide(color: p.line)),
    ),
    child: Material(
      type: MaterialType.transparency,
      child: _line((c) {
        final on = c == _sort, figure = c != _Column.name;
        final title = switch (c) {
          _Column.name => _byName(t, _feed.by),
          _Column.count => t.requests,
          _Column.failed => t.failed,
          _Column.received => t.received,
          _Column.sent => t.sent,
          _Column.median => t.statsMedian,
          _Column.p95 => 'P95',
          _Column.time => t.statsTime,
        };
        final cell = Semantics(
          button: true,
          child: InkWell(
            onTap: () => _sortBy(c),
            hoverColor: p.hover,
            mouseCursor: SystemMouseCursors.basic,
            child: SizedBox(
              height: 24,
              child: Row(
                mainAxisAlignment: figure ? MainAxisAlignment.end : MainAxisAlignment.start,
                children: [
                  Flexible(
                    child: Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.small.copyWith(color: on ? p.ink : p.faint),
                    ),
                  ),
                  if (on) Icon(_down ? CupertinoIcons.arrow_down : CupertinoIcons.arrow_up, size: 9, color: p.ink),
                ],
              ),
            ),
          ),
        );
        if (!c.isTime) return cell;
        return Tooltip(message: [if (c == _Column.p95) t.statsP95Help, t.statsTimesHelp].join('\n'), child: cell);
      }),
    ),
  );

  Widget _cells(Palette p, Stat r, String name, {bool on = false, TextStyle style = const TextStyle()}) => _line((c) {
    final colour = on ? p.onSelection : p.ink;
    if (c == _Column.name) {
      final text = Text(
        name,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: style.copyWith(color: colour),
      );
      return r.path.isEmpty ? text : Tooltip(message: name, child: text);
    }
    String time(Duration d) => r.timed == 0 ? '–' : formatTime(d);
    return Text(
      switch (c) {
        _Column.name => '',
        _Column.count => '${r.count}',
        _Column.failed => '${r.failed}',
        _Column.received => formatSize(r.received),
        _Column.sent => formatSize(r.sent),
        _Column.median => time(r.median),
        _Column.p95 => time(r.p95),
        _Column.time => time(r.time),
      },
      maxLines: 1,
      textAlign: TextAlign.end,
      style: Type.small
          .merge(Type.figures)
          .merge(style)
          .copyWith(color: c == _Column.failed && r.failed > 0 && !on ? p.danger : colour),
    );
  });

  Widget _row(Palette p, StatsBy by, Stat r) {
    final on = _chosen(by, r);
    final name = r.name.isEmpty
        ? '–'
        : by == StatsBy.path
        ? '${r.name}${r.path.isEmpty ? '/' : r.path}'
        : r.name;
    return Semantics(
      selected: on,
      child: Material(
        color: on ? p.selection : Colors.transparent,
        child: InkWell(
          onTap: _canChoose(by, r) ? () => _choose(by, r) : null,
          hoverColor: p.hover,
          mouseCursor: SystemMouseCursors.basic,
          child: Align(child: _cells(p, r, name, on: on)),
        ),
      ),
    );
  }

  String _byName(AppLocalizations t, StatsBy by) => switch (by) {
    StatsBy.host => t.fieldHost,
    StatsBy.path => t.fieldPath,
    StatsBy.app => t.fieldApp,
    StatsBy.type => t.fieldType,
  };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_feed, s]),
    builder: (context, _) {
      final t = AppLocalizations.of(context), p = Palette.of(context), stats = _feed.stats;
      final rows = _sorted(stats?.rows ?? const []);
      return Sheet(
        title: t.statistics,
        width: 980,
        height: 620,
        error: _feed.error,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 8, 14, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Segments(
                      options: [for (final by in StatsBy.values) (by, _byName(t, by))],
                      selected: _feed.by,
                      onSelect: _feed.group,
                    ),
                  ),
                  Text(
                    [
                      if (stats?.searching ?? false) t.searching,
                      if (stats != null && stats.rest > 0) t.statsRest(stats.rest),
                    ].join('   '),
                    style: Type.small.copyWith(color: p.faint),
                  ),
                ],
              ),
            ),
            _titles(t, p),
            Expanded(
              child: ListView.builder(
                itemExtent: Sizes.row,
                itemCount: rows.length,
                itemBuilder: (_, i) => _row(p, stats!.by, rows[i]),
              ),
            ),
            if (stats != null)
              Container(
                height: Sizes.row,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  border: Border(top: BorderSide(color: p.line)),
                ),
                child: _cells(p, stats.total, t.statsTotal, style: Type.strong),
              ),
          ],
        ),
      );
    },
  );
}
