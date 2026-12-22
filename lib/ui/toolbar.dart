import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'commands.dart';
import 'compose.dart';
import 'palette.dart';
import 'query_field.dart';
import 'rules.dart';
import 'segments.dart';
import 'settings.dart';
import 'window.dart';

class Toolbar extends StatelessWidget {
  const Toolbar({super.key, required this.session, required this.query, required this.onQueryDone});

  final EngineSession session;

  /// The focus of the filter field, and what follows when the user leaves it.
  final FocusNode query;
  final VoidCallback onQueryDone;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context);
    final paused = s.status?.paused ?? false;
    Widget tool(String tip, IconData icon, VoidCallback? run, [Command? command, Color? color]) => IconButton(
      tooltip: command == null ? tip : '$tip  ${command.keys}',
      icon: Icon(icon, size: 16, color: color),
      onPressed: run,
    );
    return Container(
      height: Sizes.toolbar,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: WindowBar(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sizes.gap),
          child: Row(
            children: [
              Segments(
                options: [('', t.all), ('json', t.json), ('stream', t.streams), ('error', t.errors)],
                selected: s.filter.only,
                onSelect: (only) => s.setFilter(s.filter.copyWith(only: only)),
              ),
              const SizedBox(width: Sizes.gap),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 420),
                    child: QueryField(session: s, focus: query, onDone: onQueryDone),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              tool(
                paused ? t.resume : t.pause,
                paused ? CupertinoIcons.play_fill : CupertinoIcons.pause,
                () => unawaited(RequestActions(context, s).pause()),
                Command.pause,
                paused ? p.accent : null,
              ),
              tool(t.compose, CupertinoIcons.plus, () => unawaited(compose(context, s)), Command.compose),
              tool(t.rules, CupertinoIcons.slider_horizontal_3, () => unawaited(showRules(context, s)), Command.rules),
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
    );
  }
}
