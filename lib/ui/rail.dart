import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'drafts.dart';
import 'palette.dart';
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
  Widget build(BuildContext context) =>
      ListenableBuilder(listenable: Drafts.of(session), builder: (context, _) => _build(context));

  Widget _build(BuildContext context) {
    final drafts = Drafts.of(session);
    final s = session, t = AppLocalizations.of(context), f = s.filter;
    // The one that is shown opens and closes the panel with the sources.
    Widget list(String name, IconData icon, {required bool marked}) {
      final chosen = f.marked == marked, on = chosen && !drafts.shown;
      return _Item(
        tooltip: on ? '$name\n${t.showSources}' : name,
        icon: icon,
        on: on,
        // Or a closed panel would make requests look lost.
        dot: on && !s.prefs.sources && (f.app.isNotEmpty || f.host.isNotEmpty),
        onTap: on
            ? onSources
            : () {
                drafts.hide();
                if (!chosen) s.setFilter(f.copyWith(marked: marked));
              },
      );
    }

    return SizedBox(
      width: Sizes.rail,
      child: Column(
        children: [
          list(t.requests, CupertinoIcons.tray, marked: false),
          list(t.markedOnes, CupertinoIcons.bookmark, marked: true),
          _Item(
            tooltip: '${t.favorites}  ${Command.favorites.keys}',
            icon: CupertinoIcons.chevron_left_slash_chevron_right,
            on: drafts.shown,
            onTap: drafts.showPage,
          ),
          _Item(
            tooltip: '${t.rules}  ${Command.rules.keys}',
            icon: CupertinoIcons.slider_horizontal_3,
            onTap: () => unawaited(showRules(context, s)),
          ),
          const Spacer(),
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
  const _Item({required this.tooltip, required this.icon, this.on = false, this.dot = false, required this.onTap});

  final String tooltip;
  final IconData icon;
  final bool on;

  /// Whether only a part is listed, for a reason that is not on screen.
  final bool dot;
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
              child: SizedBox.square(
                dimension: 34,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Icon(icon, size: 17, color: on ? p.accent : p.ink),
                    if (dot)
                      Positioned(
                        top: 5,
                        right: 5,
                        child: Container(
                          width: 6,
                          height: 6,
                          decoration: BoxDecoration(color: p.warning, shape: BoxShape.circle),
                        ),
                      ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
