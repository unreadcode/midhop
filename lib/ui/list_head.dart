import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'filter_form.dart';
import 'palette.dart';
import 'panel.dart';

/// The top of the list: the kinds of requests, and the filter form if it is open.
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
          start: _Kinds(
            chosen: s.filter.only,
            onChoose: (only) => s.setFilter(s.filter.copyWith(only: only)),
          ),
          tools: [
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

/// Every click adds a kind or takes it away; the first one takes all away.
class _Kinds extends StatelessWidget {
  const _Kinds({required this.chosen, required this.onChoose});

  final String chosen;
  final ValueChanged<String> onChoose;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), on = chosen.split(',');
    String name(String kind) => switch (kind) {
      'http' || 'https' || 'json' || 'xml' || 'html' || 'js' || 'sse' => kind.toUpperCase(),
      'ws' => 'WebSocket',
      'h1' => 'HTTP/1',
      'h2' => 'HTTP/2',
      'text' => t.text,
      'image' => t.images,
      'media' => t.media,
      'binary' => t.binary,
      'error' => t.errors,
      _ => kind,
    };
    void toggle(String kind) => onChoose(
      [
        for (final k in kinds.expand((group) => group))
          if (on.contains(k) != (k == kind)) k,
      ].join(','),
    );
    Widget chip(String label, bool active, VoidCallback onTap) => Semantics(
      selected: active,
      button: true,
      child: Material(
        color: active ? p.raised : Colors.transparent,
        borderRadius: Sizes.innerRadius,
        child: InkWell(
          onTap: onTap,
          hoverColor: p.hover,
          borderRadius: Sizes.innerRadius,
          mouseCursor: SystemMouseCursors.basic,
          child: Container(
            height: Sizes.tab,
            padding: const EdgeInsets.symmetric(horizontal: 6),
            alignment: Alignment.center,
            child: Text(label, maxLines: 1, style: Type.small.copyWith(color: active ? p.ink : p.faint)),
          ),
        ),
      ),
    );
    return Row(
      children: [
        chip(t.all, chosen.isEmpty, () => onChoose('')),
        for (final group in kinds) ...[
          Container(width: 1, height: 12, margin: const EdgeInsets.symmetric(horizontal: 4), color: p.edge),
          for (final k in group) chip(name(k), on.contains(k), () => toggle(k)),
        ],
      ],
    );
  }
}
