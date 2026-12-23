import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/environments.dart';
import '../engine/http_file.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'compose.dart';
import 'environments.dart';
import 'method_tag.dart';
import 'palette.dart';
import 'sheet.dart';
import 'take_value.dart';
import 'window.dart';
import 'windows.dart';

/// The requests that the user keeps, in a file of the app and in others.
Future<void> showFavorites(BuildContext context, EngineSession session) => showSheet<void>(
  context,
  kind: 'favorites',
  builder: (_) => _Favorites(session: session),
);

/// The name of a file as the user knows it.
String sourceName(AppLocalizations t, EngineSession session, String path) =>
    path == session.favorites ? t.ownFavorites : path.split(Platform.pathSeparator).last;

/// What went wrong with a favourite, in words; null if that is unknown.
String? favoriteProblem(AppLocalizations t, Object e) => switch (e) {
  NotStorable() => t.favoriteUnfit,
  ChangedMeanwhile() => t.favoriteChanged,
  MissingVariables(:final names) => t.favoriteMissing(names.join(', ')),
  BadEnvironments(:final path) => t.environmentsBad(path),
  FileSystemException(:final path, :final osError, :final message) => '${path ?? ''}: ${osError?.message ?? message}',
  FormatException() => t.notText,
  _ => null,
};

/// Asks for a name and a file, and keeps the request there. Returns the file,
/// or null if the user changed their mind.
Future<HttpSource?> keepFavorite(BuildContext context, EngineSession session, Saved request) => showDialog<HttpSource>(
  context: context,
  builder: (_) => _Keep(session: session, request: request),
);

class _Keep extends StatefulWidget {
  const _Keep({required this.session, required this.request});

  final EngineSession session;
  final Saved request;

  @override
  State<_Keep> createState() => _KeepState();
}

class _KeepState extends State<_Keep> {
  late final _name = TextEditingController(text: _suggestion);
  late String _path = widget.session.favorites;
  String _error = '';
  bool _saving = false;

  /// The path says more than the host, which is in the list anyway.
  String get _suggestion {
    final r = widget.request, path = Uri.tryParse(r.url)?.path ?? '';
    return '${r.method} ${path.isEmpty ? '/' : path}';
  }

  @override
  void initState() {
    super.initState();
    _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (_saving) return;
    _saving = true;
    final r = widget.request, t = AppLocalizations.of(context);
    try {
      final source = await HttpSource.load(_path, mayMiss: true);
      await source.change(
        to: Saved(name: _name.text, method: r.method, url: r.url, headers: r.headers, body: r.body, http1: r.http1),
      );
      final now = await HttpSource.load(_path);
      if (mounted) Navigator.pop(context, now);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    } finally {
      _saving = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), s = widget.session;
    return AlertDialog(
      title: Text(t.addFavorite, style: Type.heading),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Field(label: t.favoriteName, controller: _name, autofocus: true, onSubmitted: (_) => unawaited(_save())),
              if (s.prefs.httpFiles.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final path in [s.favorites, ...s.prefs.httpFiles])
                      Tooltip(
                        message: path,
                        child: ChoiceChip(
                          label: Text(sourceName(t, s, path)),
                          showCheckmark: false,
                          selected: path == _path,
                          onSelected: (_) => setState(() => _path = path),
                        ),
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 12),
              Text(t.favoriteSecrets, style: Type.small.copyWith(color: p.faint)),
              if (_error.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(_error, style: Type.small.copyWith(color: p.danger)),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(onPressed: () => unawaited(_save()), child: Text(t.save)),
      ],
    );
  }
}

class _Favorites extends StatefulWidget {
  const _Favorites({required this.session});

  final EngineSession session;

  @override
  State<_Favorites> createState() => _FavoritesState();
}

class _FavoritesState extends State<_Favorites> {
  final _query = TextEditingController();
  List<HttpSource>? _sources;
  Set<String> _environments = {};
  String _error = '';
  bool _busy = false;

  EngineSession get _session => widget.session;

  @override
  void initState() {
    super.initState();
    Environments.saved.addListener(_environmentsChanged);
    unawaited(_load());
  }

  @override
  void dispose() {
    Environments.saved.removeListener(_environmentsChanged);
    _query.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final sources = await Future.wait([
      HttpSource.load(_session.favorites, mayMiss: true),
      for (final path in _session.prefs.httpFiles) HttpSource.load(path),
    ]);
    if (!mounted) return;
    _sources = sources;
    _environmentsChanged();
  }

  void _environmentsChanged() => setState(
    () => _environments = {for (final s in _sources ?? const <HttpSource>[]) ...Environments.near(s.path).names},
  );

  Future<void> _try(Future<void> Function() work) async {
    if (_busy) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await work();
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e) ?? (e is IOException ? t.goneNow : null);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _send(HttpSource source, Saved r) => _try(() async {
    final t = AppLocalizations.of(context);
    final ready = await source.ready(r, _session.prefs.environment.value);
    final id = await _session.connected.replay(
      method: ready.method,
      url: ready.url,
      headers: ready.headers,
      body: ready.body,
      http1: ready.http1,
    );
    followUp(t, _session, id, source, saved: r);
    if (!mounted) return;
    _session.select(id, open: true);
    closeSheet(context);
  });

  Future<void> _edit(HttpSource source, Saved r) async {
    final sent = await compose(context, _session, source: source, saved: r);
    if (!mounted) return;
    if (sent) return closeSheet(context);
    await _load();
  }

  Future<void> _remove(HttpSource source, Saved r) async {
    final t = AppLocalizations.of(context);
    final yes = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.deleteFavorite, style: Type.heading),
        content: Text(_label(r)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t.delete)),
        ],
      ),
    );
    if (yes != true || !mounted) return;
    await _try(() => source.change(old: r));
    await _load();
  }

  Future<void> _open() async {
    final path = await pickFile(), files = _session.prefs.httpFiles;
    if (path == null || !mounted || path == _session.favorites || files.contains(path)) return;
    _session.prefs
      ..httpFiles = [...files, path]
      ..save();
    await _load();
  }

  /// The file itself stays.
  void _close(HttpSource source) {
    _session.prefs
      ..httpFiles = [
        for (final path in _session.prefs.httpFiles)
          if (path != source.path) path,
      ]
      ..save();
    unawaited(_load());
  }

  static String _label(Saved r) => r.name.isEmpty ? r.url : r.name;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final sources = _sources, query = _query.text.trim().toLowerCase();
    bool shown(Saved r) => '${r.name} ${r.method} ${r.url}'.toLowerCase().contains(query);
    final none = sources != null && sources.length == 1 && sources.single.file.requests.isEmpty;
    return Sheet(
      title: t.favorites,
      width: 720,
      height: 560,
      error: _error,
      leading: hasFileDialogs ? OutlinedButton(onPressed: () => unawaited(_open()), child: Text(t.openHttpFile)) : null,
      child: sources == null
          ? const SizedBox()
          : Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (!none)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: _query,
                            autofocus: true,
                            style: Type.body,
                            onChanged: (_) => setState(() {}),
                            decoration: searchDecoration(
                              p,
                              hint: t.findFavorite,
                              clearTip: t.clearFilter,
                              onClear: query.isEmpty ? null : () => setState(_query.clear),
                            ),
                          ),
                        ),
                        const SizedBox(width: 10),
                        EnvironmentChoice(session: _session, names: _environments),
                        // With several files, each may have its own.
                        if (sources.length == 1) EditEnvironments(session: _session, path: sources.single.path),
                      ],
                    ),
                  ),
                Expanded(
                  child: ListView(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 12),
                    children: [
                      for (final source in sources) ...[
                        if (sources.length > 1 || source.error.isNotEmpty) _head(t, p, source),
                        for (final r in source.file.requests)
                          if (shown(r)) _row(t, p, source, r),
                      ],
                      if (sources.first.file.requests.isEmpty && query.isEmpty && sources.first.error.isEmpty)
                        Padding(
                          padding: const EdgeInsets.all(8),
                          child: Text(t.favoritesHelp, style: Type.small.copyWith(color: p.faint)),
                        ),
                    ],
                  ),
                ),
              ],
            ),
    );
  }

  Widget _head(AppLocalizations t, Palette p, HttpSource source) => Padding(
    padding: const EdgeInsets.fromLTRB(8, 8, 0, 2),
    child: SizedBox(
      height: Sizes.control,
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Tooltip(
                    message: source.path,
                    child: Text(
                      sourceName(t, _session, source.path),
                      overflow: TextOverflow.ellipsis,
                      style: Type.strong,
                    ),
                  ),
                ),
                if (source.error.isNotEmpty)
                  Flexible(
                    child: Padding(
                      padding: const EdgeInsets.only(left: 10),
                      child: Text(
                        source.error,
                        overflow: TextOverflow.ellipsis,
                        style: Type.small.copyWith(color: p.warning),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          if (_sources!.length > 1 && source.error.isEmpty) EditEnvironments(session: _session, path: source.path),
          if (source.path != _session.favorites)
            IconButton(
              tooltip: t.closeHttpFile,
              icon: Icon(CupertinoIcons.xmark, size: 13, color: p.faint),
              onPressed: () => _close(source),
            ),
        ],
      ),
    ),
  );

  Widget _row(AppLocalizations t, Palette p, HttpSource source, Saved r) => Material(
    type: MaterialType.transparency,
    child: InkWell(
      onTap: () => unawaited(_edit(source, r)),
      hoverColor: p.hover,
      borderRadius: Sizes.radius,
      mouseCursor: SystemMouseCursors.basic,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(8, 5, 0, 5),
        child: Row(
          children: [
            MethodTag(r.method),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(_label(r), maxLines: 1, overflow: TextOverflow.ellipsis),
                  if (r.name.isNotEmpty)
                    Text(
                      r.url,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: Type.small.copyWith(color: p.faint),
                    ),
                ],
              ),
            ),
            IconButton(
              tooltip: t.send,
              icon: Icon(CupertinoIcons.paperplane, size: 15, color: p.accent),
              onPressed: _busy ? null : () => unawaited(_send(source, r)),
            ),
            IconButton(
              tooltip: t.delete,
              icon: Icon(CupertinoIcons.trash, size: 15, color: p.faint),
              onPressed: _busy ? null : () => unawaited(_remove(source, r)),
            ),
          ],
        ),
      ),
    ),
  );
}
