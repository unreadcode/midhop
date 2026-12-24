import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/environments.dart';
import '../engine/graphql_request.dart';
import '../engine/http_file.dart';
import '../engine/library.dart';
import '../engine/imported.dart';
import '../engine/openapi.dart';
import '../engine/postman.dart';
import '../engine/postman_export.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'compose.dart';
import 'context_menu.dart';
import 'cookies.dart';
import 'drafts.dart';
import 'environments.dart';
import 'favorites.dart';
import 'kept_menu.dart';
import 'new_request.dart';
import 'palette.dart';
import 'panel.dart';
import 'run_group.dart';
import 'sheet.dart';
import 'window.dart';

/// The kept requests: the groups with what is in them, then those without one.
class LibraryPane extends StatefulWidget {
  const LibraryPane({super.key, required this.session});

  final EngineSession session;

  @override
  State<LibraryPane> createState() => _LibraryPaneState();
}

class _LibraryPaneState extends State<LibraryPane> {
  final _query = TextEditingController();
  Set<String> _environments = {};
  String _error = '';
  bool _shown = false;

  EngineSession get _session => widget.session;
  late final Library _library = libraryOf(_session);
  late final Drafts _drafts = Drafts.of(_session);

  @override
  void initState() {
    super.initState();
    _library.addListener(_changed);
    HttpSource.saved.addListener(_reload);
    Environments.saved.addListener(_changed);
    _drafts.addListener(_opened);
    _opened();
  }

  @override
  void dispose() {
    _library.removeListener(_changed);
    HttpSource.saved.removeListener(_reload);
    Environments.saved.removeListener(_changed);
    _drafts.removeListener(_opened);
    _query.dispose();
    super.dispose();
  }

  void _reload() => unawaited(_library.load());

  /// Other programs may have changed the files while something else was shown.
  void _opened() {
    if (_drafts.shown && !_shown) _reload();
    _shown = _drafts.shown;
  }

  void _changed() {
    if (!mounted) return;
    setState(() => _environments = environmentNames(_session));
  }

  Future<void> _try(Future<void> Function() work) async {
    final t = AppLocalizations.of(context);
    setState(() => _error = '');
    try {
      await work();
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
      _reload();
    }
  }

  Future<void> _ask(String title, String label, String now, Future<void> Function(String) keep) => showDialog<void>(
    context: context,
    builder: (_) => _Name(title: title, label: label, now: now, keep: keep),
  );

  bool _isOpen(String path) => !_session.prefs.folded.contains(path);

  void _fold(String path) => setState(() {
    final folded = _session.prefs.folded;
    folded.contains(path) ? folded.remove(path) : folded.add(path);
    _session.prefs.save();
  });

  void _newGroup(AppLocalizations t) => unawaited(_ask(t.newGroup, t.groupName, '', _library.addGroup));

  void _renameGroup(AppLocalizations t, HttpSource g) => unawaited(
    _ask(t.renameThis, t.groupName, Library.nameOf(g.path), (name) async {
      final to = await _library.renameGroup(g.path, name);
      if (to == g.path) return;
      if (_session.prefs.folded.remove(g.path)) {
        _session.prefs
          ..folded.add(to)
          ..save();
      }
      final now = _library.at(to);
      followFile(_session, g.path, now);
    }),
  );

  Future<bool> _sure(AppLocalizations t, String title, String text) async =>
      await showDialog<bool>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text(title, style: Type.heading),
          content: Text(text),
          actions: [
            TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
            FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t.delete)),
          ],
        ),
      ) ??
      false;

  Future<void> _removeGroup(AppLocalizations t, HttpSource g) async {
    final text = t.deleteGroupHelp(Library.nameOf(g.path), g.file.requests.length);
    if (!await _sure(t, t.deleteGroup, text) || !mounted) return;
    await _try(() async {
      await _library.removeGroup(g.path);
      // What is open can be kept somewhere else.
      followFile(_session, g.path);
    });
  }

  Future<void> _openFile() async {
    final path = await pickFile(), files = _session.prefs.httpFiles;
    if (path == null || !mounted) return;
    if (RegExp(r'\.(json|ya?ml)$', caseSensitive: false).hasMatch(path)) return _import(path);
    if (_library.isOwn(path) || files.contains(path)) return;
    _session.prefs
      ..httpFiles = [...files, path]
      ..save();
    _reload();
  }

  /// Not [Isolate.run] within a method, which would want to take the page along.
  static Future<Imported> _read(String text, String directory) {
    Imported read() => OpenApi.parse(text) ?? Postman.parse(text, directory: directory);
    return text.length > 1 << 19 ? Isolate.run(read) : Future.sync(read);
  }

  /// Takes over what Postman exported, or what an API description has.
  Future<void> _import(String path) => _try(() async {
    final file = File(path);
    final from = await _read(await file.readAsString(), file.parent.path);
    final (groups, environment) = await from.keepIn(_library);
    final prefs = _session.prefs;
    if (environment.isNotEmpty && prefs.environment.value.isEmpty) prefs.environment.value = environment;
    if (groups.length > 1) prefs.folded.addAll(groups); // or there is only a long list
    prefs.save();
    if (mounted) setState(() {});
    if (mounted && from.left.isNotEmpty) {
      final t = AppLocalizations.of(context);
      final title = from.isEnvironment ? t.leftOut : '${t.imported(from.count)} · ${t.leftOut}';
      await showDialog<void>(
        context: context,
        builder: (_) => _LeftOut(title: title, left: from.left),
      );
    }
  });

  /// Writes a group as it is in its file.
  Future<void> _export(AppLocalizations t, HttpSource g) => _try(() async {
    final name = _library.isOwn(g.path) ? Library.nameOf(g.path) : g.path.split(Platform.pathSeparator).last;
    final path = await pickSave('${name.replaceAll(RegExp(r'[/\\:*?"<>|\x00-\x1f]'), '-')}.postman_collection.json');
    if (path == null) return;
    final now = await HttpSource.load(g.path);
    if (now.error.isNotEmpty) throw FileSystemException(now.error, g.path);
    final to = PostmanExport.of(name, now.file, directory: File(g.path).absolute.parent.path);
    await to.save(path);
    if (!mounted) return;
    if (to.left.isEmpty && to.needed.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(t.exported(path))));
      return;
    }
    final saved = t.exported(path.split(Platform.pathSeparator).last);
    await showDialog<void>(
      context: context,
      builder: (_) => _LeftOut(
        title: to.left.isEmpty ? saved : '$saved · ${t.leftOut}',
        left: to.left,
        requests: t.exportSockets,
        needed: to.needed,
      ),
    );
  });

  /// The file itself stays.
  void _closeFile(HttpSource g) {
    _session.prefs
      ..httpFiles = [
        for (final path in _session.prefs.httpFiles)
          if (path != g.path) path,
      ]
      ..save();
    _reload();
  }

  static String _label(Saved r) => r.name.isEmpty ? r.url : r.name;

  void _rename(AppLocalizations t, HttpSource source, Saved r) =>
      unawaited(_ask(t.renameThis, t.favoriteName, r.name, (name) => renameKept(_session, source, r, name)));

  Future<void> _move(HttpSource source, Saved r, String to) => _try(() async {
    final change = await _library.move(source, r, to);
    // As it reads there.
    await _library.load();
    followKept(_session, change, _library.at(to));
  });

  Future<void> _remove(AppLocalizations t, HttpSource source, Saved r) async {
    if (!await _sure(t, t.deleteFavorite, _label(r)) || !mounted) return;
    await _try(() async {
      followKept(_session, await source.change(old: r));
    });
  }

  Widget _item(String label, VoidCallback run) => MenuItemButton(onPressed: run, child: Text(label));

  List<Widget> _groupMenu(AppLocalizations t, HttpSource g) => [
    if (g.error.isEmpty)
      SubmenuButton(
        menuChildren: newRequestItems((kind) => unawaited(newRequest(context, _session, kind: kind, group: g.path))),
        child: Text(t.compose),
      ),
    if (g.file.requests.isNotEmpty) _item(t.runGroup, () => unawaited(showRun(context, _session, g.path))),
    if (hasFileDialogs && g.error.isEmpty && g.file.requests.isNotEmpty)
      _item(t.exportPostman, () => unawaited(_export(t, g))),
    if (_library.isOwn(g.path)) ...[
      _item(t.renameThis, () => _renameGroup(t, g)),
      const Divider(height: 9),
      _item(t.delete, () => unawaited(_removeGroup(t, g))),
    ] else ...[
      if (g.error.isEmpty) _item(t.editEnvironments, () => unawaited(showEnvironments(context, _session, g.path))),
      _item(t.closeHttpFile, () => _closeFile(g)),
    ],
  ];

  List<Widget> _requestMenu(AppLocalizations t, HttpSource source, Saved r) => [
    _item(t.renameThis, () => _rename(t, source, r)),
    ...keptCopies(context, _session, source, r, _try),
    SubmenuButton(
      menuChildren: [
        for (final path in [
          _session.favorites,
          for (final g in _library.groups)
            if (g.error.isEmpty) g.path,
        ])
          if (path != source.path) _item(sourceName(t, _session, path), () => unawaited(_move(source, r, path))),
      ],
      child: Text(t.moveTo),
    ),
    const Divider(height: 9),
    _item(t.delete, () => unawaited(_remove(t, source, r))),
  ];

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final query = _query.text.trim().toLowerCase(), loose = _library.loose;
    bool shown(Saved r) => '${r.name} ${r.method} ${r.url}'.toLowerCase().contains(query);
    Widget request(HttpSource source, Saved r, {bool inGroup = false}) => _Request(
      draft: _drafts,
      source: source,
      request: r,
      label: _label(r),
      indent: inGroup ? 20 : 0,
      menu: () => _requestMenu(t, source, r),
      onTap: () => compose(_session, source: source, saved: r),
    );
    final rows = <Widget Function()>[
      for (final g in _library.groups)
        if (query.isEmpty ||
            sourceName(t, _session, g.path).toLowerCase().contains(query) ||
            g.file.requests.any(shown)) ...[
          () => _Group(
            name: sourceName(t, _session, g.path),
            path: _library.isOwn(g.path) ? '' : g.path,
            error: g.error,
            open: query.isNotEmpty || _isOpen(g.path),
            onFold: () => _fold(g.path),
            onNew: g.error.isEmpty
                ? (kind) => unawaited(newRequest(context, _session, kind: kind, group: g.path))
                : null,
            menu: () => _groupMenu(t, g),
          ),
          if (query.isNotEmpty || _isOpen(g.path))
            for (final r in g.file.requests)
              if (shown(r)) () => request(g, r, inGroup: true),
        ],
      for (final r in loose?.file.requests ?? const <Saved>[])
        if (shown(r)) () => request(loose!, r),
    ];
    final error = _error.isNotEmpty ? _error : loose?.error ?? '';
    return Panel(
      head: PanelHead(
        title: t.favorites,
        tools: [
          IconButton(
            tooltip: t.newGroup,
            icon: const Icon(CupertinoIcons.folder_badge_plus),
            onPressed: () => _newGroup(t),
          ),
          if (hasFileDialogs)
            IconButton(
              tooltip: t.openHttpFile,
              icon: const Icon(CupertinoIcons.folder_open),
              onPressed: () => unawaited(_openFile()),
            ),
          NewRequestButton(
            icon: const Icon(CupertinoIcons.plus),
            onChoose: (kind) => unawaited(newRequest(context, _session, kind: kind)),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
            child: TextField(
              controller: _query,
              style: Type.body,
              onChanged: (_) => setState(() {}),
              decoration: searchDecoration(
                p,
                hint: t.findFavorite,
                clearTip: t.clearFilter,
                onClear: _query.text.isEmpty ? null : () => setState(_query.clear),
              ),
            ),
          ),
          if (error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
              child: Text(error, style: Type.small.copyWith(color: p.danger)),
            ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(4),
              itemExtent: 28,
              itemCount: rows.length,
              itemBuilder: (_, i) => rows[i](),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(6, 2, 4, 6),
            child: Row(
              children: [
                Expanded(
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: EnvironmentChoice(session: _session, names: _environments),
                  ),
                ),
                ShowCookies(session: _session),
                EditEnvironments(session: _session, path: _session.favorites),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _Group extends StatefulWidget {
  const _Group({
    required this.name,
    required this.path,
    required this.error,
    required this.open,
    required this.onFold,
    required this.onNew,
    required this.menu,
  });

  /// The file, if it is not one of the app, and why it cannot be read.
  final String name, path, error;
  final bool open;
  final VoidCallback onFold;
  final ValueChanged<RequestKind>? onNew;
  final List<Widget> Function() menu;

  @override
  State<_Group> createState() => _GroupState();
}

class _GroupState extends State<_Group> {
  final _menu = GlobalKey<ContextMenuState>();

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), w = widget;
    final small = IconButton.styleFrom(minimumSize: const Size.square(22), maximumSize: const Size.square(22));
    final row = Semantics(
      button: true,
      expanded: w.open,
      child: InkWell(
        onTap: w.onFold,
        hoverColor: p.hover,
        borderRadius: Sizes.innerRadius,
        mouseCursor: SystemMouseCursors.basic,
        child: Padding(
          padding: const EdgeInsets.only(left: 8, right: 2),
          child: Row(
            children: [
              Icon(w.open ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right, size: 9, color: p.faint),
              const SizedBox(width: 6),
              Icon(
                w.error.isEmpty ? CupertinoIcons.folder : CupertinoIcons.exclamationmark_triangle,
                size: 14,
                color: w.error.isEmpty ? p.ink : p.warning,
              ),
              const SizedBox(width: 7),
              Expanded(child: Text(w.name, maxLines: 1, overflow: TextOverflow.ellipsis)),
              if (w.onNew != null)
                NewRequestButton(
                  tooltip: t.compose,
                  style: small,
                  icon: Icon(CupertinoIcons.plus, size: 12, color: p.faint),
                  onChoose: w.onNew!,
                ),
              IconButton(
                tooltip: t.more,
                style: small,
                icon: Icon(CupertinoIcons.ellipsis, size: 13, color: p.faint),
                onPressed: () {
                  final size = context.size!;
                  _menu.currentState!.open(Offset(size.width - 24, size.height));
                },
              ),
            ],
          ),
        ),
      ),
    );
    final about = [w.path, w.error].where((s) => s.isNotEmpty).join('\n');
    return Material(
      type: MaterialType.transparency,
      child: ContextMenu(
        key: _menu,
        items: w.menu,
        child: about.isEmpty ? row : Tooltip(message: about, child: row),
      ),
    );
  }
}

class _Request extends StatelessWidget {
  const _Request({
    required this.draft,
    required this.source,
    required this.request,
    required this.label,
    required this.indent,
    required this.menu,
    required this.onTap,
  });

  final Drafts draft;
  final HttpSource source;
  final Saved request;
  final String label;
  final double indent;
  final List<Widget> Function() menu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) {
      final now = draft.current;
      return now == null
          ? _row(context, false)
          : ListenableBuilder(listenable: now, builder: (context, _) => _row(context, now.isFor(source, request)));
    },
  );

  Widget _row(BuildContext context, bool on) {
    final p = Palette.of(context), socket = request.method == 'WEBSOCKET';
    final method = switch (request.method) {
      'WEBSOCKET' => 'WS',
      graphqlMethod => 'GQL',
      'DELETE' => 'DEL',
      'OPTIONS' => 'OPT',
      final m => m,
    };
    return ContextMenu(
      items: menu,
      child: Tooltip(
        message:
            '${socket
                ? 'WebSocket'
                : request.method == graphqlMethod
                ? 'GraphQL'
                : request.method} ${request.url}',
        waitDuration: const Duration(milliseconds: 800),
        child: Semantics(
          selected: on,
          button: true,
          child: Material(
            color: on ? p.selection : Colors.transparent,
            borderRadius: Sizes.innerRadius,
            child: InkWell(
              onTap: onTap,
              hoverColor: p.hover,
              borderRadius: Sizes.innerRadius,
              mouseCursor: SystemMouseCursors.basic,
              child: Padding(
                padding: EdgeInsets.only(left: 8 + indent, right: 8),
                child: Row(
                  children: [
                    SizedBox(
                      width: 38,
                      child: Text(
                        method,
                        maxLines: 1,
                        overflow: TextOverflow.clip,
                        softWrap: false,
                        style: Type.tag.copyWith(
                          color: on ? p.onSelection : (p.methods[request.method] ?? p.otherMethod).$2,
                        ),
                      ),
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: on ? p.onSelection : p.ink),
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

/// Tells what an import or an export could not bring along.
class _LeftOut extends StatelessWidget {
  const _LeftOut({required this.title, required this.left, this.requests, this.needed = const {}});

  final String title;
  final Map<LeftOut, Set<String>> left;

  /// What the requests are that are missing, if not those of an import.
  final String? requests;

  /// Variables that the other program has to be given.
  final Set<String> needed;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    return AlertDialog(
      title: Text(title, style: Type.heading),
      content: SizedBox(
        width: 420,
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              for (final what in [...LeftOut.values, null])
                if (what == null ? needed : left[what] case final names? when names.isNotEmpty) ...[
                  Text(switch (what) {
                    null => t.exportNeeds,
                    LeftOut.request => requests ?? t.leftRequests,
                    LeftOut.auth => t.authorization,
                    LeftOut.script => t.leftScripts,
                    LeftOut.body => t.leftBodies,
                    LeftOut.file => t.leftFiles,
                    LeftOut.reference => t.leftReferences,
                    LeftOut.variable => t.leftVariables,
                  }, style: Type.strong),
                  Padding(
                    padding: const EdgeInsets.only(top: 3, bottom: 12),
                    child: SelectableText(names.join('\n'), style: Type.small.copyWith(color: p.faint)),
                  ),
                ],
            ],
          ),
        ),
      ),
      actions: [FilledButton(onPressed: () => Navigator.pop(context), child: Text(t.close))],
    );
  }
}

/// Asks for a name, and stays open while it cannot be used.
class _Name extends StatefulWidget {
  const _Name({required this.title, required this.label, required this.now, required this.keep});

  final String title, label, now;
  final Future<void> Function(String) keep;

  @override
  State<_Name> createState() => _NameState();
}

class _NameState extends State<_Name> {
  late final _name = TextEditingController(text: widget.now);
  String _error = '';
  bool _busy = false;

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
    if (_busy || _name.text.trim().isEmpty) return;
    _busy = true;
    final t = AppLocalizations.of(context);
    try {
      await widget.keep(_name.text);
      if (mounted) Navigator.pop(context);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    } finally {
      _busy = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    return AlertDialog(
      title: Text(widget.title, style: Type.heading),
      content: SizedBox(
        width: 340,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Field(label: widget.label, controller: _name, autofocus: true, onSubmitted: (_) => unawaited(_save())),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(_error, style: Type.small.copyWith(color: p.danger)),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(onPressed: () => unawaited(_save()), child: Text(t.save)),
      ],
    );
  }
}
