import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'commands.dart';
import 'compose.dart';
import 'palette.dart';
import 'panel.dart';
import 'phone.dart';
import 'status_strip.dart';
import 'window.dart';

/// The top of the window: whether and where Tapira captures, and what does not
/// need a request.
class Toolbar extends StatelessWidget {
  const Toolbar({super.key, required this.session});

  final EngineSession session;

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
              const SizedBox(width: 8),
              BarButton(
                tooltip: '${t.compose}  ${Command.compose.keys}',
                icon: CupertinoIcons.plus,
                label: t.compose,
                onTap: () => unawaited(compose(context, s)),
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
