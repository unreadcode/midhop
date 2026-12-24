import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/graphql_request.dart';
import '../engine/client.dart';
import '../engine/environments.dart';
import '../engine/format.dart';
import '../engine/run.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'checks.dart';
import 'detail.dart';
import 'environments.dart';
import 'favorites.dart';
import 'drafts.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// Opens the requests in the file [path] to send them one after the other.
/// Nothing is sent before the user says so.
Future<void> showRun(BuildContext context, EngineSession session, String path) => showSheet<void>(
  context,
  kind: 'run $path',
  builder: (_) => RunSheet(session: session, path: path),
);

class RunSheet extends StatefulWidget {
  const RunSheet({super.key, required this.session, required this.path});

  final EngineSession session;
  final String path;

  @override
  State<RunSheet> createState() => _RunSheetState();
}

class _RunSheetState extends State<RunSheet> {
  late final _run = GroupRun(widget.session, widget.path);

  /// The one whose answer is shown.
  RunItem? _shown;
  String _error = '';

  @override
  void dispose() {
    _run.dispose();
    super.dispose();
  }

  String _problem(AppLocalizations t, Object e) =>
      favoriteProblem(t, e) ??
      switch (e) {
        TookTooLong() => t.runTooLong,
        IsSocket() => 'WebSocket',
        EngineError(:final message) => message,
        _ => t.goneNow,
      };

  /// What the user should know of a request besides its status.
  String _about(AppLocalizations t, RunItem i) => [
    if (i.problem case final e?) _problem(t, e),
    if (i.detail?.error case final e? when e.isNotEmpty) e,
    if (i.detail?.fault case final f?) [f.kind, for (final e in f.errors) e.message].join('\n'),
    if (i.detail?.grpc case (final code, final text) when code > 0) 'gRPC ${grpcName(code)}\n$text'.trim(),
    for (final c in i.broken) checkedText(t, c),
    if (i.missing.isNotEmpty) t.valuesMissing([for (final m in i.missing) '${m.name} (${m.path})'].join(', ')),
  ].join('\n');

  Future<void> _move(int from, int to) async {
    final t = AppLocalizations.of(context);
    setState(() => _error = '');
    try {
      if (await _run.move(from, to) case final change?) followKept(widget.session, change);
    } on Exception catch (e) {
      if (mounted) setState(() => _error = _problem(t, e));
      _run.reload();
    }
  }

  Widget _row(AppLocalizations t, Palette p, RunItem i, int at) {
    final d = i.detail, r = i.request, about = _about(t, i), on = i == _shown;
    final can = RunItem.canRun(r), failed = i.state == RunState.failed;
    final faint = on ? p.onSelection : p.faint;
    final row = Material(
      color: on ? p.selection : Colors.transparent,
      borderRadius: Sizes.innerRadius,
      child: InkWell(
        onTap: () => setState(() => _shown = i),
        hoverColor: p.hover,
        borderRadius: Sizes.innerRadius,
        mouseCursor: SystemMouseCursors.basic,
        child: Padding(
          padding: const EdgeInsets.only(left: 2, right: 10),
          child: Row(
            children: [
              SizedBox(
                width: 28,
                child: Checkbox(
                  value: i.on,
                  onChanged: can && !_run.running ? (v) => _run.choose(i, on: v!) : null,
                ),
              ),
              SizedBox(
                width: 46,
                child: Text(
                  !can
                      ? 'WS'
                      : r.method == graphqlMethod
                      ? 'GQL'
                      : r.method,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  softWrap: false,
                  style: Type.tag.copyWith(color: on ? p.onSelection : (p.methods[r.method] ?? p.otherMethod).$2),
                ),
              ),
              Expanded(
                child: Text(
                  r.name.isEmpty ? r.url : r.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: on ? p.onSelection : (i.on ? p.ink : p.faint)),
                ),
              ),
              const SizedBox(width: 8),
              if (i.state == RunState.running)
                const SizedBox.square(dimension: 12, child: CircularProgressIndicator(strokeWidth: 1.5))
              else if (i.state != RunState.waiting) ...[
                if (d != null && d.done) Text(formatTime(d.duration), style: Type.small.copyWith(color: faint)),
                const SizedBox(width: 8),
                if (i.broken.isNotEmpty || i.missing.isNotEmpty) ...[
                  Icon(CupertinoIcons.exclamationmark_circle, size: 14, color: on ? p.onSelection : p.danger),
                  const SizedBox(width: 6),
                ],
                if (d != null && d.status > 0)
                  Text(
                    '${d.status}',
                    style: Type.strong.copyWith(
                      color: on
                          ? p.onSelection
                          : signalColor(p, status: failed ? d.status : 200, failed: failed && d.status < 400),
                    ),
                  )
                else
                  Icon(CupertinoIcons.exclamationmark_circle, size: 14, color: on ? p.onSelection : p.danger),
              ],
            ],
          ),
        ),
      ),
    );
    return ReorderableDragStartListener(
      key: ObjectKey(i),
      index: at,
      enabled: !_run.running,
      child: about.isEmpty ? row : Tooltip(message: about, child: row),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_run, widget.session]),
    builder: (context, _) {
      final t = AppLocalizations.of(context), p = Palette.of(context), items = _run.items;
      final shown = items.contains(_shown) ? _shown : null, count = _run.chosen.length;
      final about = shown == null ? '' : _about(t, shown);
      return Sheet(
        title: t.runTitle(sourceName(t, widget.session, widget.path)),
        width: 960,
        height: 620,
        error: _error.isNotEmpty ? _error : _run.error,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            EnvironmentChoice(session: widget.session, names: Environments.near(widget.path).names),
            const SizedBox(width: 10),
            InkWell(
              onTap: () => _run.setStopAtFailure(!_run.stopAtFailure),
              mouseCursor: SystemMouseCursors.basic,
              borderRadius: Sizes.innerRadius,
              child: Row(
                children: [
                  Checkbox(value: _run.stopAtFailure, onChanged: (v) => _run.setStopAtFailure(v!)),
                  const SizedBox(width: 4),
                  Text(t.stopAtFailure),
                  const SizedBox(width: 6),
                ],
              ),
            ),
            if (_run.finished > 0) ...[
              const SizedBox(width: 10),
              Text('${_run.finished} / $count', style: Type.small.copyWith(color: p.faint)),
              if (_run.failures > 0) ...[
                const SizedBox(width: 8),
                Text(t.runFailures(_run.failures), style: Type.small.copyWith(color: p.danger)),
              ],
            ],
          ],
        ),
        actions: [
          if (_run.running)
            OutlinedButton(onPressed: _run.stop, child: Text(t.stopRun))
          else
            FilledButton(onPressed: count == 0 ? null : () => unawaited(_run.start()), child: Text(t.startRun)),
        ],
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: 380,
              child: ReorderableListView.builder(
                padding: const EdgeInsets.all(6),
                buildDefaultDragHandles: false,
                itemExtent: 30,
                itemCount: items.length,
                onReorderItem: (from, to) => unawaited(_move(from, to)),
                itemBuilder: (_, i) => _row(t, p, items[i], i),
              ),
            ),
            VerticalDivider(width: 1, thickness: 1, color: p.line),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (about.isNotEmpty)
                      ConstrainedBox(
                        // Leaves room for the answer, however much there is to say.
                        constraints: BoxConstraints(maxHeight: box.maxHeight * .4),
                        child: SingleChildScrollView(
                          padding: const EdgeInsets.fromLTRB(14, 10, 14, 6),
                          child: SelectableText(
                            about,
                            style: Type.small.copyWith(color: shown?.state == RunState.passed ? p.faint : p.danger),
                          ),
                        ),
                      ),
                    Expanded(
                      child: shown?.id == null || widget.session.client == null
                          ? const SizedBox()
                          : DetailPane(
                              key: ValueKey(shown!.id),
                              session: widget.session,
                              id: shown.id!,
                              onClose: () => setState(() => _shown = null),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      );
    },
  );
}
