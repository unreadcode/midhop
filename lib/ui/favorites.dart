import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../engine/copy_as.dart';
import '../engine/environments.dart';
import '../engine/http_file.dart';
import '../engine/library.dart';
import '../engine/imported.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'sheet.dart';

/// The name of a file as the user knows it.
String sourceName(AppLocalizations t, EngineSession session, String path) => path == session.favorites
    ? t.ownFavorites
    : libraryOf(session).isOwn(path)
    ? Library.nameOf(path)
    : path.split(Platform.pathSeparator).last;

final _libraries = Expando<Library>();

/// The requests that the user keeps.
Library libraryOf(EngineSession session) =>
    _libraries[session] ??= Library(session.favorites, () => session.prefs.httpFiles);

/// What went wrong with a favourite, in words; null if that is unknown.
String? favoriteProblem(AppLocalizations t, Object e) => switch (e) {
  NotStorable() => t.favoriteUnfit,
  NotImportable() => t.notImportable,
  NotWritable() => t.notWritable,
  ChangedMeanwhile() => t.favoriteChanged,
  GroupExists(:final name) => t.groupExists(name),
  MissingVariables(:final names) => t.favoriteMissing(names.join(', ')),
  BadEnvironments(:final path) => t.environmentsBad(path),
  FileSystemException(:final path, :final osError, :final message) => '${path ?? ''}: ${osError?.message ?? message}',
  FormatException() => t.notText,
  _ => null,
};

/// Asks for a name and a group, at first [group], and keeps the request there.
/// Returns the file, or null if the user changed their mind.
Future<HttpSource?> keepFavorite(BuildContext context, EngineSession session, Saved request, {String? group}) =>
    showDialog<HttpSource>(
      context: context,
      builder: (_) => _Keep(session: session, request: request, group: group),
    );

/// The path says more than the host, which is in the list anyway.
String proposedName(Saved r) {
  if (r.name.isNotEmpty) return r.name;
  final path = Uri.tryParse(r.url)?.path ?? '';
  return '${r.method} ${path.isEmpty ? '/' : path}';
}

class _Keep extends StatefulWidget {
  const _Keep({required this.session, required this.request, this.group});

  final EngineSession session;
  final Saved request;
  final String? group;

  @override
  State<_Keep> createState() => _KeepState();
}

class _KeepState extends State<_Keep> {
  late final _name = TextEditingController(text: proposedName(widget.request));
  late String _path = widget.group ?? widget.session.favorites;
  String _error = '';
  bool _saving = false;

  @override
  void initState() {
    super.initState();
    unawaited(
      libraryOf(widget.session).load().then((_) {
        if (!mounted) return;
        setState(() {
          // The group may be gone.
          if (!libraryOf(widget.session).groups.any((g) => g.path == _path)) _path = widget.session.favorites;
        });
      }),
    );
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
        to: Saved(
          name: _name.text,
          method: r.method,
          url: r.url,
          headers: r.headers,
          body: r.body,
          http1: r.http1,
          takes: r.takes,
          checks: r.checks,
          files: r.files,
        ),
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
    final groups = libraryOf(s).groups.where((g) => g.error.isEmpty);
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
              if (groups.isNotEmpty) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final path in [s.favorites, for (final g in groups) g.path])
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
