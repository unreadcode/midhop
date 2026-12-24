import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/cookies.dart';
import '../engine/environments.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'favorites.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// The names of the environments that the kept requests have now, except those
/// in the files of [but].
Set<String> environmentNames(EngineSession session, {Environments? but}) => {
  for (final s in libraryOf(session).all)
    if (Environments.near(s.path) case final e when e.path != but?.path) ...e.names,
};

/// Opens the environments for the requests in the file [path].
Future<void> showEnvironments(BuildContext context, EngineSession session, String path) {
  final environments = Environments.near(path);
  return showSheet<void>(
    context,
    kind: 'environments ${environments.path}',
    dismissible: false, // what was typed would be gone
    builder: (_) => _Editor(session: session, environments: environments),
  );
}

class EditEnvironments extends StatelessWidget {
  const EditEnvironments({super.key, required this.session, required this.path});

  final EngineSession session;
  final String path;

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: AppLocalizations.of(context).editEnvironments,
    icon: Icon(CupertinoIcons.slider_horizontal_3, size: 14, color: Palette.of(context).faint),
    onPressed: () => unawaited(showEnvironments(context, session, path)),
  );
}

/// Chooses which of the environments [names] is in use, everywhere at once.
class EnvironmentChoice extends StatelessWidget {
  const EnvironmentChoice({super.key, required this.session, required this.names});

  final EngineSession session;
  final Iterable<String> names;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), prefs = session.prefs;
    return ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 180),
      child: ValueListenableBuilder(
        valueListenable: prefs.environment,
        builder: (context, now, _) => Choice<String>(
          filled: true,
          tooltip: t.environment,
          value: now,
          options: [
            ('', t.noEnvironment),
            // One that is missing here is in use all the same.
            for (final name in {...names, if (now.isNotEmpty) now}) (name, name),
          ],
          onChoose: (v) => prefs
            ..environment.value = v
            ..save(),
        ),
      ),
    );
  }
}

class _Variable {
  _Variable(EnvironmentValue v)
    : name = TextEditingController(text: v.name),
      value = TextEditingController(text: v.value),
      private = v.private;

  final TextEditingController name, value;
  bool private;

  bool get blank => name.text.trim().isEmpty && value.text.isEmpty;

  void dispose() {
    name.dispose();
    value.dispose();
  }
}

class _Fields {
  _Fields(Environment e)
    : was = e.was,
      name = TextEditingController(text: e.name),
      variables = [for (final v in e.values) _Variable(v)] {
    grow();
  }

  /// There is always an empty row at the end.
  void grow() {
    if (variables.isEmpty || !variables.last.blank) variables.add(_Variable(EnvironmentValue('', '')));
  }

  final String? was;
  final TextEditingController name;
  final List<_Variable> variables;

  Environment get now => Environment(name.text.trim(), was: was, [
    for (final v in variables)
      if (!v.blank) EnvironmentValue(v.name.text.trim(), v.value.text, private: v.private),
  ]);

  void dispose() {
    name.dispose();
    for (final v in variables) {
      v.dispose();
    }
  }
}

class _Editor extends StatefulWidget {
  const _Editor({required this.session, required this.environments});

  final EngineSession session;
  final Environments environments;

  @override
  State<_Editor> createState() => _EditorState();
}

class _EditorState extends State<_Editor> {
  late final _all = [for (final e in widget.environments.toEdit()) _Fields(e)];
  late _Fields _shown;
  final _gone = <void Function()>[]; // still shown until the next frame
  String _error = '';

  /// Whether there were none at all.
  late final bool _first = _all.length == 1;

  @override
  void initState() {
    super.initState();
    final chosen = widget.session.prefs.environment.value;
    if (_first) _all.add(_blank('dev'));
    _shown = _all.where((e) => e.was == chosen).firstOrNull ?? _all[1];
  }

  static _Fields _blank(String name) => _Fields(Environment(name, []));

  @override
  void dispose() {
    for (final e in _all) {
      e.dispose();
    }
    for (final dispose in _gone) {
      dispose();
    }
    super.dispose();
  }

  void _add() => setState(() {
    // With the names that the one shown has, as their values are what differs.
    final like = _shown == _all.first ? const <_Variable>[] : _shown.variables.where((v) => !v.blank);
    _shown = _Fields(Environment('', [for (final v in like) EnvironmentValue(v.name.text, '', private: v.private)]));
    _all.add(_shown);
  });

  void _remove() => setState(() {
    _gone.add(_shown.dispose);
    final i = _all.indexOf(_shown);
    _all.removeAt(i);
    _shown = _all[i < _all.length ? i : i - 1];
  });

  void _save() {
    final t = AppLocalizations.of(context), prefs = widget.session.prefs;
    try {
      widget.environments.save([for (final e in _all) e.now]);
    } on EnvironmentError catch (e) {
      return setState(
        () => _error = switch (e.problem) {
          EnvironmentProblem.noName => t.environmentUnnamed,
          EnvironmentProblem.sameName || EnvironmentProblem.sameVariable => t.nameTwice(e.name),
          EnvironmentProblem.badVariable => t.badVariable(e.name),
        },
      );
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      return setState(() => _error = problem);
    }
    // Another file may have environments of the same name, whose cookies stay.
    final others = environmentNames(widget.session, but: widget.environments);
    Cookies.of(widget.session).renamed({
      for (final name in widget.environments.names)
        if (!others.contains(name))
          name: switch (_all.where((e) => e.was == name).firstOrNull?.now.name) {
            final now? when !others.contains(now) => now,
            _ => null,
          },
    });
    final now = prefs.environment.value;
    final next = _first && now.isEmpty
        ? (_shown == _all.first ? '' : _shown.now.name)
        : _all.where((e) => e.was == now).firstOrNull?.now.name;
    // A chosen one that is not from here stays.
    if (next != null || widget.environments.names.contains(now)) {
      prefs
        ..environment.value = next ?? ''
        ..save();
    }
    closeSheet(context);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), all = widget.environments;
    if (all.bad.isNotEmpty) {
      return Sheet(
        title: t.environments,
        width: 680,
        height: 460,
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: SelectableText(t.environmentsBad(all.bad), style: TextStyle(color: p.warning)),
        ),
      );
    }
    return Sheet(
      title: t.environments,
      width: 680,
      height: 460,
      error: _error,
      actions: [
        TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
        FilledButton(onPressed: _save, child: Text(t.save)),
      ],
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            width: 176,
            decoration: BoxDecoration(
              color: p.band,
              border: Border(right: BorderSide(color: p.line)),
            ),
            child: ListView(
              padding: const EdgeInsets.all(6),
              children: [
                for (final e in _all)
                  ListenableBuilder(
                    listenable: e.name,
                    builder: (context, _) {
                      final name = e.name.text.trim();
                      return _Item(
                        icon: e == _all.first ? CupertinoIcons.globe : CupertinoIcons.cube,
                        label: e == _all.first ? t.allEnvironments : (name.isEmpty ? t.newEnvironment : name),
                        tooltip: e == _all.first ? t.allEnvironmentsHelp : '',
                        selected: e == _shown,
                        onTap: () => setState(() => _shown = e),
                      );
                    },
                  ),
                _Item(icon: CupertinoIcons.plus, label: t.addEnvironment, faint: true, onTap: _add),
              ],
            ),
          ),
          Expanded(
            child: ListView(
              key: ObjectKey(_shown),
              padding: const EdgeInsets.fromLTRB(16, 14, 10, 14),
              children: [
                if (_shown != _all.first) ...[
                  Row(
                    children: [
                      Expanded(
                        child: Field(
                          controller: _shown.name,
                          hint: t.environmentName,
                          autofocus: _shown.name.text.isEmpty,
                        ),
                      ),
                      const SizedBox(width: 4),
                      IconButton(
                        tooltip: t.removeEnvironment,
                        icon: Icon(CupertinoIcons.trash, size: 14, color: p.faint),
                        onPressed: _remove,
                      ),
                    ],
                  ),
                  Padding(
                    padding: const EdgeInsets.only(top: 14, bottom: 14, right: 6),
                    child: Divider(height: 1, thickness: 1, color: p.line),
                  ),
                ],
                for (final v in _shown.variables) _row(t, p, v),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _row(AppLocalizations t, Palette p, _Variable v) {
    void typed(String _) => setState(_shown.grow);
    final last = v == _shown.variables.last;
    Widget tool(Widget child) => SizedBox.square(dimension: Sizes.control, child: last ? null : child);
    return Padding(
      key: ObjectKey(v),
      padding: const EdgeInsets.only(bottom: 6),
      child: Row(
        children: [
          Expanded(
            flex: 2,
            child: Field(controller: v.name, hint: t.variableName, mono: true, onChanged: typed),
          ),
          const SizedBox(width: 6),
          Expanded(
            flex: 3,
            child: Field(controller: v.value, hint: t.variableValue, mono: true, onChanged: typed),
          ),
          const SizedBox(width: 4),
          tool(
            IconButton(
              tooltip: v.private
                  ? t.variablePrivate(widget.environments.privatePath)
                  : t.variablePublic(widget.environments.path),
              icon: Icon(
                v.private ? CupertinoIcons.lock_fill : CupertinoIcons.lock_open,
                size: 13,
                color: v.private ? p.accent : p.faint,
              ),
              onPressed: () => setState(() => v.private = !v.private),
            ),
          ),
          tool(
            IconButton(
              tooltip: t.removeVariable,
              icon: Icon(CupertinoIcons.minus, size: 13, color: p.faint),
              onPressed: () => setState(() {
                _shown.variables.remove(v);
                _gone.add(v.dispose);
              }),
            ),
          ),
        ],
      ),
    );
  }
}

/// An environment in the list at the side.
class _Item extends StatelessWidget {
  const _Item({
    required this.icon,
    required this.label,
    this.tooltip = '',
    this.selected = false,
    this.faint = false,
    required this.onTap,
  });

  final IconData icon;
  final String label, tooltip;
  final bool selected, faint;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), ink = selected ? p.onSelection : (faint ? p.faint : p.ink);
    return Tooltip(
      message: tooltip,
      child: Semantics(
        selected: selected,
        button: true,
        child: Material(
          color: selected ? p.selection : Colors.transparent,
          borderRadius: Sizes.innerRadius,
          child: InkWell(
            onTap: onTap,
            hoverColor: p.hover,
            borderRadius: Sizes.innerRadius,
            mouseCursor: SystemMouseCursors.basic,
            child: Container(
              height: Sizes.row,
              padding: const EdgeInsets.symmetric(horizontal: 8),
              child: Row(
                children: [
                  Icon(icon, size: 13, color: ink),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: ink),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
