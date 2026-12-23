import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'filter_form.dart';
import 'palette.dart';
import 'panel.dart';
import 'segments.dart';

/// The top of the list: the kinds of requests, their order, and the filter form
/// if it is open.
class ListHead extends StatelessWidget {
  const ListHead({
    super.key,
    required this.session,
    required this.query,
    required this.onQueryDone,
    required this.onFilter,
  });

  final EngineSession session;

  /// The focus of the filter field, and what follows when the user leaves it.
  final FocusNode query;
  final VoidCallback onQueryDone;

  /// Opens or closes the filter form.
  final VoidCallback onFilter;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context);
    return Column(
      children: [
        PanelHead(
          start: Segments(
            options: [('', t.all), ('json', t.json), ('stream', t.streams), ('error', t.errors)],
            selected: s.filter.only,
            onSelect: (only) => s.setFilter(s.filter.copyWith(only: only)),
          ),
          tools: [
            _Order(session: s),
            // Coloured while conditions apply, so that a closed form does not
            // make requests look lost.
            Semantics(
              toggled: s.filtering,
              child: IconButton(
                tooltip:
                    '${t.filterKey}${s.filter.where.isEmpty ? '' : ' (${s.filter.where.length})'}'
                    '  ${Command.filter.keys}',
                style: s.filtering ? IconButton.styleFrom(backgroundColor: p.raised) : null,
                icon: Icon(
                  CupertinoIcons.search,
                  color: s.filterError.isNotEmpty
                      ? p.danger
                      : s.filter.where.isNotEmpty
                      ? p.accent
                      : null,
                ),
                onPressed: onFilter,
              ),
            ),
            IconButton(
              tooltip: '${t.clear}  ${Command.clear.keys}',
              icon: const Icon(CupertinoIcons.trash),
              onPressed: s.count <= s.filter.after ? null : s.clear,
            ),
          ],
        ),
        if (s.filtering) FilterForm(session: s, focus: query, onDone: onQueryDone),
      ],
    );
  }
}

/// Chooses what the list is sorted by. Choosing the same again turns it round.
class _Order extends StatelessWidget {
  const _Order({required this.session});

  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), f = session.filter;
    void sort(String by) => session.setFilter(f.copyWith(sort: by));
    Widget item(String name, String column, {bool down = false}) {
      final usual = down ? '-$column' : column, other = down ? column : '-$column';
      final on = f.sort == usual || f.sort == other;
      return MenuItemButton(
        onPressed: () => sort(f.sort == usual ? other : usual),
        trailingIcon: on
            ? Icon(f.sort == column ? CupertinoIcons.arrow_up : CupertinoIcons.arrow_down, size: 12, color: p.accent)
            : null,
        child: Text(name),
      );
    }

    return MenuAnchor(
      consumeOutsideTap: true,
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        MenuItemButton(
          onPressed: () => sort(''),
          trailingIcon: f.sort.isEmpty ? Icon(CupertinoIcons.checkmark, size: 12, color: p.accent) : null,
          child: Text(t.byArrival),
        ),
        const Divider(height: 9),
        item(t.time, 'time', down: true),
        item(t.size, 'size', down: true),
        item(t.status, 'status'),
        item(t.method, 'method'),
        item(t.address, 'url'),
        item(t.type, 'type'),
      ],
      builder: (_, menu, _) => IconButton(
        tooltip: t.sortBy,
        icon: Icon(CupertinoIcons.arrow_up_arrow_down, size: 14, color: f.sort.isEmpty ? null : p.accent),
        onPressed: () => menu.isOpen ? menu.close() : menu.open(),
      ),
    );
  }
}
