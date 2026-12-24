import 'dart:async';

import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/environments.dart';
import '../engine/http_file.dart';
import '../engine/session.dart';
import '../engine/take.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'drafts.dart';
import 'favorites.dart';
import 'palette.dart';
import 'sheet.dart';

/// Keeps what the request asks for once its answer is there. [source] is the
/// file it is from, and [saved] what it was there, if it is the same still.
/// The values go to the [environment] that it was sent in.
void followUp(
  AppLocalizations t,
  EngineSession session,
  int id,
  HttpSource source, {
  required String environment,
  Saved? saved,
  List<Take>? takes,
}) {
  if (saved != null) session.sentFrom[id] = (source.path, saved);
  final all = takes ?? saved?.takes ?? const [], client = session.client;
  if (all.isEmpty || client == null) return;
  unawaited(() async {
    try {
      final missing = await takeAll(client, id, all, source: source.path, environment: environment);
      final kept = [
        for (final take in all)
          if (!missing.contains(take)) take.name,
      ];
      session.say(
        [
          if (kept.isNotEmpty) t.valuesKept(kept.join(', '), environment.isEmpty ? t.allEnvironments : environment),
          if (missing.isNotEmpty) t.valuesMissing([for (final m in missing) '${m.name} (${m.path})'].join(', ')),
        ].join('\n'),
      );
    } on Exception catch (e) {
      session.say(favoriteProblem(t, e) ?? (e is EngineError ? e.message : t.goneNow));
    }
  }());
}

/// Asks for a name, and keeps a value of the answer to the request [id] as a
/// variable. [path] leads to it, if that is known.
Future<bool> keepValue(
  BuildContext context,
  EngineSession session, {
  required int id,
  required String? path,
  required String value,
}) async =>
    await showDialog<bool>(
      context: context,
      builder: (_) => _KeepValue(session: session, path: path, value: value, from: session.sentFrom[id]),
    ) ??
    false;

class _KeepValue extends StatefulWidget {
  const _KeepValue({required this.session, required this.path, required this.value, required this.from});

  final EngineSession session;
  final String? path;
  final String value;

  /// The kept request that was sent, and its file.
  final (String, Saved)? from;

  @override
  State<_KeepValue> createState() => _KeepValueState();
}

class _KeepValueState extends State<_KeepValue> {
  late final _name = TextEditingController(text: _suggestion);
  late String _path = widget.from?.$1 ?? widget.session.favorites;
  late String _environment = widget.session.prefs.environment.value;
  late bool _always = _canRepeat;
  String _error = '';

  /// The last name on the way to it.
  String get _suggestion {
    final names = RegExp(r'[\p{L}_][\p{L}\p{N}_-]*', unicode: true).allMatches(widget.path ?? '');
    return names.isEmpty ? '' : names.last[0]!;
  }

  bool get _canRepeat => widget.from != null && widget.path != null && Take('x', widget.path!).valid;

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
    final t = AppLocalizations.of(context), name = _name.text.trim();
    if (!Environments.isVariable(name)) return setState(() => _error = t.badVariable(name));
    try {
      Environments.near(_path).put(_environment, {name: widget.value});
      if (widget.from case (final path, final saved) when _always && path == _path) {
        final now = saved.taking([
          for (final take in saved.takes)
            if (take.name != name) take,
          Take(name, widget.path!),
        ]);
        // The file as its tab knows it tells it from an equal request there.
        final tab = Drafts.of(widget.session).list.where((d) => identical(d.saved, saved)).firstOrNull;
        final source = tab?.source ?? await HttpSource.load(path);
        final (after, at) = await source.change(old: saved, to: now);
        final r = tab == null ? source.file.requests.elementAtOrNull(at) : null;
        // The next value of the same answer adds to this.
        followKept(widget.session, source, r ?? saved, after, at);
      }
      if (mounted) Navigator.pop(context, true);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), s = widget.session, from = widget.from;
    final files = {s.favorites, ...s.prefs.httpFiles, ?from?.$1};
    return AlertDialog(
      title: Text(t.keepValue, style: Type.heading),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                widget.value,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: Type.mono.copyWith(color: p.faint),
              ),
              const SizedBox(height: 12),
              Field(
                label: t.variableName,
                controller: _name,
                mono: true,
                autofocus: true,
                onSubmitted: (_) => unawaited(_save()),
              ),
              if (files.length > 1) ...[
                const SizedBox(height: 12),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final path in files)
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
              Row(
                children: [
                  Text(t.environment, style: Type.small.copyWith(color: p.faint)),
                  const SizedBox(width: 10),
                  Flexible(
                    child: Choice<String>(
                      filled: true,
                      tooltip: t.environment,
                      value: _environment,
                      options: [
                        ('', t.allEnvironments),
                        for (final name in {
                          ...Environments.near(_path).names,
                          if (_environment.isNotEmpty) _environment,
                        })
                          (name, name),
                      ],
                      onChoose: (v) => setState(() => _environment = v),
                    ),
                  ),
                ],
              ),
              if (_canRepeat && from!.$1 == _path)
                CheckboxListTile(
                  value: _always,
                  onChanged: (v) => setState(() => _always = v!),
                  contentPadding: EdgeInsets.zero,
                  controlAffinity: ListTileControlAffinity.leading,
                  title: Text(t.keepAlways(from.$2.name.isEmpty ? from.$2.url : from.$2.name), style: Type.body),
                ),
              const SizedBox(height: 12),
              Text(t.keepValueHelp(Environments.privateName), style: Type.small.copyWith(color: p.faint)),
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

/// The fields of a [Take].
class TakeFields {
  TakeFields(Take t, VoidCallback changed)
    : name = TextEditingController(text: t.name)..addListener(changed),
      path = TextEditingController(text: t.path)..addListener(changed);

  final TextEditingController name, path;

  Take get value => Take(name.text.trim(), path.text.trim());
  bool get blank => value.name.isEmpty && value.path.isEmpty;

  void dispose() {
    name.dispose();
    path.dispose();
  }
}
