import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'favorites.dart';
import 'palette.dart';
import 'phone.dart';
import 'rules.dart';
import 'settings.dart';

/// The icons at the left edge: which requests are listed, and the windows that
/// do not belong to a request.
class Rail extends StatelessWidget {
  const Rail({super.key, required this.session, required this.onSources});

  final EngineSession session;

  /// Opens or closes the panel with the sources.
  final VoidCallback onSources;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), f = s.filter;
    return SizedBox(
      width: Sizes.rail,
      child: Column(
        children: [
          _Item(
            tooltip: t.requests,
            icon: CupertinoIcons.tray,
            on: !f.marked,
            onTap: () => s.setFilter(f.copyWith(marked: false)),
          ),
          _Item(
            tooltip: t.markedOnes,
            icon: CupertinoIcons.bookmark,
            on: f.marked,
            onTap: () => s.setFilter(f.copyWith(marked: true)),
          ),
          _Item(
            tooltip: '${t.favorites}  ${Command.favorites.keys}',
            icon: CupertinoIcons.star,
            onTap: () => unawaited(showFavorites(context, s)),
          ),
          _Item(
            tooltip: '${t.rules}  ${Command.rules.keys}',
            icon: CupertinoIcons.slider_horizontal_3,
            onTap: () => unawaited(showRules(context, s)),
          ),
          const Spacer(),
          _Item(
            tooltip: t.phone,
            icon: CupertinoIcons.device_phone_portrait,
            marked: s.status?.shared.isNotEmpty ?? false,
            onTap: () => unawaited(showPhone(context, s)),
          ),
          _Item(
            tooltip: t.showSources,
            icon: CupertinoIcons.sidebar_left,
            // Coloured while a source is chosen, so that a closed panel does
            // not make requests look lost.
            on: s.prefs.sources,
            marked: f.app.isNotEmpty || f.host.isNotEmpty,
            onTap: onSources,
          ),
          _Item(
            tooltip: '${t.settings}  ${Command.settings.keys}',
            icon: CupertinoIcons.gear_alt,
            onTap: () => unawaited(showSettings(context, s)),
          ),
        ],
      ),
    );
  }
}

class _Item extends StatelessWidget {
  const _Item({required this.tooltip, required this.icon, this.on = false, bool? marked, required this.onTap})
    : marked = marked ?? on;

  final String tooltip;
  final IconData icon;
  final bool on, marked;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 4),
      child: Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          selected: on,
          child: Material(
            color: on ? p.sheet : Colors.transparent,
            borderRadius: Sizes.radius,
            child: InkWell(
              onTap: onTap,
              hoverColor: p.hover,
              borderRadius: Sizes.radius,
              mouseCursor: SystemMouseCursors.basic,
              child: SizedBox.square(dimension: 34, child: Icon(icon, size: 17, color: marked ? p.accent : p.ink)),
            ),
          ),
        ),
      ),
    );
  }
}
