import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'commands.dart';
import 'palette.dart';
import 'panel.dart';
import 'phone.dart';
import 'status_strip.dart';
import 'window.dart';

/// The top of the window: whether and where Midhop captures, and what does not
/// need a request.
class Toolbar extends StatelessWidget {
  const Toolbar({super.key, required this.session, this.open = openPage});

  final EngineSession session;

  /// Shows a page in the browser.
  final Future<bool> Function(String url) open;

  Future<void> _show(String page) async {
    if (!await open(page)) session.say(page); // to be typed, at least
  }

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context);
    final paused = s.status?.paused ?? false;
    return SizedBox(
      height: Sizes.toolbar,
      child: WindowBar(
        child: Padding(
          // On macOS the traffic lights come first.
          padding: EdgeInsets.only(left: drawsTitleBar ? 92 : Sizes.rail, right: Sizes.gap),
          child: Row(
            children: [
              Expanded(
                child: Row(
                  children: [
                    Flexible(child: StatusStrip(session: s)),
                    const SizedBox(width: 8),
                    BarButton(
                      tooltip: '${paused ? t.resume : t.pause}  ${Command.pause.keys}',
                      icon: paused ? CupertinoIcons.play_fill : CupertinoIcons.pause,
                      label: paused ? t.resumeShort : t.pauseShort,
                      color: paused ? p.warning : null,
                      onTap: () => unawaited(RequestActions(context, s).pause()),
                    ),
                    const SizedBox(width: 8),
                    BarButton(
                      tooltip: t.phone,
                      icon: Icons.phonelink_ring_outlined,
                      // Coloured while other devices can use the proxy.
                      color: s.status?.shared.isNotEmpty ?? false ? p.accent : null,
                      onTap: () => unawaited(showPhone(context, s)),
                    ),
                  ],
                ),
              ),
              ListenableBuilder(
                listenable: s.updates,
                builder: (context, _) => switch (s.updates.newer) {
                  null => const SizedBox.shrink(),
                  final newer => Padding(
                    padding: const EdgeInsets.only(left: 8),
                    child: BarButton(
                      tooltip: t.updateFound(newer.version),
                      icon: CupertinoIcons.arrow_up_circle,
                      label: newer.version,
                      color: p.accent,
                      onTap: () => unawaited(_show(newer.page)),
                    ),
                  ),
                },
              ),
              if (hasFileDialogs) ...[
                const SizedBox(width: 8),
                BarButton(
                  tooltip: '${t.importHar}  ${Command.import.keys}',
                  icon: CupertinoIcons.square_arrow_down,
                  onTap: () => unawaited(RequestActions(context, s).import()),
                ),
                const SizedBox(width: 8),
                BarButton(
                  tooltip: t.exportHar,
                  icon: CupertinoIcons.square_arrow_up,
                  onTap: s.total == 0 ? null : () => unawaited(RequestActions(context, s).export()),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
