import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/code.dart';
import '../engine/cookies.dart';
import '../engine/copy_as.dart';
import '../engine/http_file.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'compose.dart';
import 'drafts.dart';

/// The items that make another one of a kept request: in its file, or as text
/// to paste elsewhere. [attempt] shows what goes wrong.
List<Widget> keptCopies(
  BuildContext context,
  EngineSession session,
  HttpSource source,
  Saved r,
  Future<void> Function(Future<void> Function()) attempt,
) {
  final t = AppLocalizations.of(context), say = RequestActions(context, session).say;
  Widget item(String label, Future<void> Function() run) =>
      MenuItemButton(onPressed: () => unawaited(attempt(run)), child: Text(label));
  Widget copy(String label, String Function(Ready) write) => item(label, () async {
    final environment = session.prefs.environment.value, ready = await source.ready(r, environment);
    // As it would be sent.
    final headers = Cookies.of(session).add(ready.headers, ready.url, environment);
    await Clipboard.setData(ClipboardData(text: write(ready.having(headers))));
    // Such as a token, which the request itself does not show.
    final values = '${r.url}\n${r.headers}\n${r.body}'.contains('{{');
    say(switch (headers != ready.headers) {
      true => values ? t.copiedWithBoth : t.copiedWithCookies,
      false => values ? t.copiedWithValues : t.copied,
    });
  });
  return [
    item(t.duplicate, () async {
      final change = await source.duplicate(r), now = change.after;
      followKept(session, change);
      compose(session, source: now, saved: now.file.requests[change.at + 1]);
    }),
    if (canBeCurl(r))
      SubmenuButton(
        menuChildren: [
          copy(t.copyCurl, curlFrom),
          if (canBeCode(r))
            SubmenuButton(
              menuChildren: [for (final l in Language.values) copy(l.title, (ready) => codeFrom(l, ready))],
              child: Text(t.copyCode),
            ),
        ],
        child: Text(t.copy),
      ),
  ];
}
