import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/format.dart';
import '../engine/models.dart';
import '../l10n/app_localizations.dart';
import 'app_icon.dart';
import 'palette.dart';

/// Everything about a request but its headers and content, in groups that can
/// be closed.
class Overview extends StatefulWidget {
  const Overview(this.detail, {super.key});

  final Detail detail;

  @override
  State<Overview> createState() => _OverviewState();
}

enum _Group { app, time, size }

class _OverviewState extends State<Overview> {
  // Kept while moving through the list.
  static final _closed = <_Group>{};

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), d = widget.detail;
    final failed = d.error.isNotEmpty, waited = d.firstByte > Duration.zero;
    final type = contentType(d.responseHeader);
    final (state, colour) = d.held.isNotEmpty
        ? (d.held == 'request' ? t.heldRequest : t.heldResponse, p.warning)
        : failed
        ? (t.failed, p.danger)
        : d.done
        ? (t.completed, null)
        : (t.receiving, p.accent);
    final groups = [
      (
        _Group.app,
        t.appGroup,
        [
          if (d.app.isNotEmpty) (t.ruleName, d.app, null),
          if (d.appPath.isNotEmpty) (t.location, d.appPath, null),
          if (d.pid > 0) (t.processId, '${d.pid}', null),
          if (d.client.isNotEmpty) (t.clientAddress, d.client, null),
        ],
      ),
      (
        _Group.time,
        t.timing,
        [
          if (d.start case final start?) (t.started, formatClock(start), null),
          if (waited) (t.waited, formatTime(d.firstByte), null),
          if (waited && d.done) (t.receivedIn, formatTime(d.duration - d.firstByte), null),
          if (d.done) (t.totalTime, formatTime(d.duration), null),
        ],
      ),
      (
        _Group.size,
        t.size,
        [
          (t.requestHeaders, formatSize(d.requestHeader.length), null),
          (t.fieldRequestBody, formatSize(d.request.size), null),
          (t.responseHeaders, formatSize(d.responseHeader.length), null),
          (t.fieldResponseBody, formatSize(d.response.size), null),
        ],
      ),
    ];
    Widget row((String, String, Color?) r) => Padding(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 3),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 124,
            child: Text(r.$1, style: TextStyle(color: p.faint)),
          ),
          const SizedBox(width: 12),
          if (r.$1 == t.ruleName) ...[
            Padding(padding: const EdgeInsets.only(top: 2), child: AppIcon(d.appPath, size: 14)),
            const SizedBox(width: 6),
          ],
          Expanded(
            child: Text(r.$2, style: Type.figures.copyWith(color: r.$3)),
          ),
        ],
      ),
    );
    return SelectionArea(
      child: ListView(
        padding: const EdgeInsets.only(top: 5, bottom: 8),
        children: [
          for (final r in [
            (t.fieldState, state, colour),
            if (d.method.isNotEmpty) (t.method, d.method, null),
            if (d.proto.isNotEmpty) (t.fieldProto, d.proto, null),
            if (d.status > 0)
              (t.statusCode, '${d.status}', d.status >= 400 ? signalColor(p, status: d.status, failed: failed) : null),
            if (d.server.isNotEmpty) (t.serverAddress, d.server, null),
            if (d.via.isNotEmpty) (t.upstream, d.via, null),
            if (type.isNotEmpty) (t.contentType, type, null),
            if (d.sentTo.isNotEmpty) (t.sentToName, d.sentTo, null),
            if (d.rules.isNotEmpty) (t.rules, d.rules.join(', '), null),
          ])
            row(r),
          for (final (group, name, rows) in groups)
            if (rows.isNotEmpty) ...[
              _GroupHead(
                name,
                open: !_closed.contains(group),
                onTap: () => setState(() => _closed.remove(group) || _closed.add(group)),
              ),
              if (!_closed.contains(group)) ...rows.map(row),
            ],
        ],
      ),
    );
  }
}

class _GroupHead extends StatelessWidget {
  const _GroupHead(this.name, {required this.open, required this.onTap});

  final String name;
  final bool open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Semantics(
        button: true,
        expanded: open,
        child: Material(
          color: p.band,
          child: InkWell(
            onTap: onTap,
            hoverColor: p.hover,
            mouseCursor: SystemMouseCursors.basic,
            child: SizedBox(
              height: 26,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 12),
                child: SelectionContainer.disabled(
                  child: Row(
                    children: [
                      Expanded(child: Text(name, style: Type.strong)),
                      Icon(open ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right, size: 11, color: p.faint),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
