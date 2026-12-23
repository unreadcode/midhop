import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'commands.dart';
import 'compose.dart';
import 'filter_form.dart';
import 'palette.dart';
import 'rules.dart';
import 'segments.dart';
import 'settings.dart';
import 'status_strip.dart';
import 'window.dart';

/// Two lines: the state with what can be done, and below it the kinds of
/// requests, with the filter form if it is open.
class Toolbar extends StatelessWidget {
  const Toolbar({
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
    final paused = s.status?.paused ?? false;
    Widget tool(String tip, IconData icon, VoidCallback? run, [Command? command, Color? color]) => IconButton(
      tooltip: command == null ? tip : '$tip  ${command.keys}',
      icon: Icon(icon, size: 16, color: color),
      onPressed: run,
    );
    final pause = paused ? t.resume : t.pause;
    final pauseIcon = Icon(paused ? CupertinoIcons.play_fill : CupertinoIcons.pause, size: 16);
    void switchPause() => unawaited(RequestActions(context, s).pause());
    final actions = SizedBox(
      height: Sizes.toolbar,
      child: WindowBar(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sizes.gap),
          child: LayoutBuilder(
            builder: (context, box) => Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: StatusStrip(session: s),
                  ),
                ),
                const SizedBox(width: 8),
                if (box.maxWidth < _roomForText)
                  tool(pause, pauseIcon.icon!, switchPause, Command.pause, paused ? p.accent : null)
                else
                  Tooltip(
                    message: '$pause  ${Command.pause.keys}',
                    child: TextButton.icon(
                      style: TextButton.styleFrom(foregroundColor: paused ? p.accent : p.ink),
                      icon: pauseIcon,
                      label: Text(paused ? t.resumeShort : t.pauseShort),
                      onPressed: switchPause,
                    ),
                  ),
                // Coloured while conditions apply, so that a closed form does not
                // make requests look lost.
                Semantics(
                  toggled: s.filtering,
                  child: IconButton(
                    tooltip:
                        '${t.filterKey}${s.filter.where.isEmpty ? '' : ' (${s.filter.where.length})'}'
                        '  ${Command.filter.keys}',
                    style: s.filtering ? IconButton.styleFrom(backgroundColor: p.sheet) : null,
                    icon: Icon(
                      CupertinoIcons.search,
                      size: 16,
                      color: s.filterError.isNotEmpty
                          ? p.danger
                          : s.filter.where.isNotEmpty
                          ? p.accent
                          : null,
                    ),
                    onPressed: onFilter,
                  ),
                ),
                tool(t.compose, CupertinoIcons.plus, () => unawaited(compose(context, s)), Command.compose),
                tool(
                  t.rules,
                  CupertinoIcons.slider_horizontal_3,
                  () => unawaited(showRules(context, s)),
                  Command.rules,
                ),
                if (hasFileDialogs)
                  tool(
                    t.exportHar,
                    CupertinoIcons.square_arrow_up,
                    s.total == 0 ? null : () => unawaited(RequestActions(context, s).export()),
                  ),
                tool(t.clear, CupertinoIcons.trash, s.count <= s.filter.after ? null : s.clear, Command.clear),
                tool(t.settings, CupertinoIcons.gear_alt, () => unawaited(showSettings(context, s)), Command.settings),
              ],
            ),
          ),
        ),
      ),
    );
    return Container(
      decoration: BoxDecoration(
        color: p.chrome,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Column(
        children: [
          actions,
          Padding(
            padding: const EdgeInsets.fromLTRB(Sizes.gap, 0, Sizes.gap, 8),
            child: LayoutBuilder(
              builder: (context, box) {
                final kinds = Segments(
                  quiet: true,
                  options: [('', t.all), ('json', t.json), ('stream', t.streams), ('error', t.errors)],
                  selected: s.filter.only,
                  onSelect: (only) => s.setFilter(s.filter.copyWith(only: only)),
                );
                if (!s.filtering) return Align(alignment: Alignment.centerLeft, child: kinds);
                final form = FilterForm(session: s, focus: query, onDone: onQueryDone);
                return box.maxWidth < _roomForText
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [kinds, const SizedBox(height: 4), form],
                      )
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          kinds,
                          const SizedBox(width: Sizes.gap),
                          Expanded(child: form),
                        ],
                      );
              },
            ),
          ),
        ],
      ),
    );
  }

  /// Below this width the buttons are icons only, and the form has a line of
  /// its own.
  static const _roomForText = 760.0;
}
