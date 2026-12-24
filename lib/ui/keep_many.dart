import 'dart:async';

import 'package:flutter/material.dart';

import '../engine/keep_many.dart';
import '../engine/library.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'compose.dart';
import 'favorites.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// Asks which of the captured requests [ids] to keep, and in which group.
/// Returns whether they were.
Future<bool> showKeepMany(BuildContext context, EngineSession session, Set<int> ids) async =>
    await showSheet<bool>(
      context,
      kind: 'keep ${(ids.toList()..sort()).join(' ')}',
      builder: (_) => KeepManySheet(session: session, ids: ids),
    ) ??
    false;

class KeepManySheet extends StatefulWidget {
  const KeepManySheet({super.key, required this.session, required this.ids});

  final EngineSession session;
  final Set<int> ids;

  @override
  State<KeepManySheet> createState() => _KeepManySheetState();
}

class _KeepManySheetState extends State<KeepManySheet> {
  late final Library _library = libraryOf(widget.session);
  late final _all = KeepMany(widget.session, widget.ids, _library, (d, body) {
    final request = savedOf(d, body);
    return request?.named(proposedName(request));
  });
  final _name = TextEditingController();

  /// The file they go to. None yet for a new group.
  late String? _path = widget.session.favorites;
  bool _useServer = false, _saving = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    unawaited(_library.load());
  }

  @override
  void dispose() {
    _all.dispose();
    _name.dispose();
    super.dispose();
  }

  bool get _ready =>
      !_saving &&
      !_all.loading &&
      !_all.lost &&
      _all.chosen.isNotEmpty &&
      (_path != null || _name.text.trim().isNotEmpty);

  Future<void> _save() async {
    if (!_ready) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _saving = true;
      _error = '';
    });
    try {
      await _all.save(path: _path, name: _name.text, useServer: _useServer && _all.serverFor(_path) != null);
      if (mounted) Navigator.pop(context, true);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  static String _reason(AppLocalizations t, KeepItem i) => switch (i.unfit) {
    Unfit.noRequest => t.noRequest,
    Unfit.notText => t.notText,
    Unfit.notAll => t.bodyNotAll,
    Unfit.format => t.favoriteUnfit,
    Unfit.gone => i.problem,
    null => i.repeated ? t.repeatedRequest : '',
  };

  Widget _row(AppLocalizations t, Palette p, KeepItem i) {
    final can = i.request != null, method = i.request?.method ?? i.method, reason = _reason(t, i);
    var name = i.request?.name ?? i.url;
    // The method has a place of its own.
    if (name.startsWith('$method ')) name = name.substring(method.length + 1);
    return Tooltip(
      message: [if (reason.isNotEmpty) reason, if (i.url.isNotEmpty) i.url].join('\n'),
      child: InkWell(
        onTap: can ? () => _all.choose(i, on: !i.on) : null,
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
                  onChanged: can ? (v) => _all.choose(i, on: v!) : null,
                ),
              ),
              SizedBox(
                width: 46,
                child: Text(
                  method == 'WEBSOCKET' ? 'WS' : method,
                  maxLines: 1,
                  overflow: TextOverflow.clip,
                  softWrap: false,
                  style: Type.tag.copyWith(color: can ? (p.methods[method] ?? p.otherMethod).$2 : p.faint),
                ),
              ),
              Expanded(
                child: Text(
                  name.isEmpty ? '#${i.id}' : name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: i.on ? p.ink : p.faint),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([_all, _library]),
    builder: (context, _) {
      final t = AppLocalizations.of(context), p = Palette.of(context), s = widget.session;
      final groups = [
        s.favorites,
        for (final g in _library.groups)
          if (g.error.isEmpty) g.path,
      ];
      // The group may be gone.
      if (_path != null && !groups.contains(_path)) _path = s.favorites;
      final server = _all.serverFor(_path);
      return Sheet(
        title: t.addFavorite,
        width: 620,
        height: 520,
        error: _error.isNotEmpty
            ? _error
            : _all.lost
            ? t.goneNow
            : _all.count > _all.total
            ? t.onlyFirst(_all.total, _all.count)
            : '',
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_all.loading) ...[
              const SizedBox.square(dimension: 12, child: CircularProgressIndicator(strokeWidth: 1.5)),
              const SizedBox(width: 8),
            ],
            Text(
              '${_all.loading || _all.lost ? _all.items.length : _all.chosen.length} / ${_all.total}',
              style: Type.small.copyWith(color: p.faint),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
          FilledButton(onPressed: _ready ? () => unawaited(_save()) : null, child: Text(t.save)),
        ],
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 10, 14, 4),
              child: Row(
                children: [
                  Flexible(
                    child: Choice<String?>(
                      filled: true,
                      tooltip: _path ?? t.newGroup,
                      value: _path,
                      options: [for (final g in groups) (g, sourceName(t, s, g)), (null, '${t.newGroup}…')],
                      onChoose: (path) => setState(() {
                        _path = path;
                        _error = '';
                      }),
                    ),
                  ),
                  if (_path == null) ...[
                    const SizedBox(width: 8),
                    Expanded(
                      child: Semantics(
                        label: t.groupName,
                        child: TextField(
                          controller: _name,
                          autofocus: true,
                          style: Type.body,
                          onChanged: (_) => setState(() => _error = ''),
                          onSubmitted: (_) => unawaited(_save()),
                          decoration: fieldDecoration(p, hint: t.groupName),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            Expanded(
              child: ListView.builder(
                padding: const EdgeInsets.all(6),
                itemExtent: 30,
                itemCount: _all.items.length,
                itemBuilder: (_, i) => _row(t, p, _all.items[i]),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 0, 14, 10),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (server != null)
                    InkWell(
                      onTap: () => setState(() => _useServer = !_useServer),
                      mouseCursor: SystemMouseCursors.basic,
                      borderRadius: Sizes.innerRadius,
                      child: Row(
                        children: [
                          SizedBox(
                            width: 28,
                            child: Checkbox(value: _useServer, onChanged: (v) => setState(() => _useServer = v!)),
                          ),
                          Expanded(
                            child: Text(
                              t.useVariable('{{${KeepMany.variable}}}', server),
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                        ],
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(6, 4, 0, 0),
                    child: Text(t.favoriteSecrets, style: Type.small.copyWith(color: p.faint)),
                  ),
                ],
              ),
            ),
          ],
        ),
      );
    },
  );
}
