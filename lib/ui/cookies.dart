import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/cookies.dart';
import '../engine/format.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'environments.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// Opens the cookies that requests from here carry in the environment in use,
/// which is one of [environments] or none.
class ShowCookies extends StatelessWidget {
  const ShowCookies({super.key, required this.session, required this.environments});

  final EngineSession session;
  final Set<String> environments;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: AppLocalizations.of(context).cookies,
    icon: Icon(Icons.cookie_outlined, size: 15, color: Palette.of(context).faint),
    onPressed: () => unawaited(
      showSheet<void>(
        context,
        kind: 'cookies',
        builder: (_) => CookieSheet(session: session, environments: environments),
      ),
    ),
  );
}

class CookieSheet extends StatelessWidget {
  const CookieSheet({super.key, required this.session, required this.environments});

  final EngineSession session;
  final Set<String> environments;

  static String _host(Cookie c) => c.subdomains ? '*.${c.host}' : c.host;

  @override
  Widget build(BuildContext context) {
    final cookies = Cookies.of(session), environment = session.prefs.environment;
    return ListenableBuilder(
      listenable: Listenable.merge([cookies, environment]),
      builder: (context, _) {
        final t = AppLocalizations.of(context), p = Palette.of(context), now = environment.value;
        final hosts = <String, List<Cookie>>{};
        for (final c in cookies.list(now)) {
          hosts.putIfAbsent(c.host, () => []).add(c);
        }
        final rows = <Widget Function()>[
          for (final host in hosts.keys.toList()..sort()) ...[
            () => Align(
              alignment: Alignment.centerLeft,
              child: Text(host, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.strong),
            ),
            for (final c in hosts[host]!) () => _row(t, p, c, () => cookies.remove(now, c)),
          ],
        ];
        return Sheet(
          title: t.cookies,
          width: 680,
          height: 460,
          leading: EnvironmentChoice(session: session, names: environments),
          actions: [
            TextButton(onPressed: rows.isEmpty ? null : () => cookies.clear(now), child: Text(t.clearConditions)),
          ],
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(20, 8, 12, 8),
            itemExtent: Sizes.row,
            itemCount: rows.length,
            itemBuilder: (_, i) => rows[i](),
          ),
        );
      },
    );
  }

  Widget _row(AppLocalizations t, Palette p, Cookie c, VoidCallback remove) => Row(
    children: [
      Expanded(
        child: Tooltip(
          message: [
            '${t.cookieFor}: ${_host(c)}${c.path}',
            if (c.until case final until?) '${t.cookieUntil}: ${formatDate(until.toLocal())}',
            if (c.secure) 'Secure',
          ].join('\n'),
          child: Row(
            children: [
              SizedBox(
                width: 180,
                child: Text(c.name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.mono),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  c.value,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: Type.mono.copyWith(color: p.faint),
                ),
              ),
            ],
          ),
        ),
      ),
      IconButton(
        tooltip: t.removeThis,
        icon: Icon(CupertinoIcons.minus, size: 13, color: p.faint),
        onPressed: remove,
      ),
    ],
  );
}
