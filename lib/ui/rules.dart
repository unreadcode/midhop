import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';
import 'windows.dart';
import 'window.dart';

String ruleName(AppLocalizations t, RuleKind k) => switch (k) {
  RuleKind.local => t.addLocal,
  RuleKind.remote => t.addRemote,
  RuleKind.block => t.addBlock,
  RuleKind.slow => t.addSlow,
  RuleKind.noCache => t.addNoCache,
  RuleKind.header => t.addHeader,
  RuleKind.body => t.addBody,
  RuleKind.script => t.addScript,
  RuleKind.pause => t.addBreakpoint,
};

String _about(AppLocalizations t, RuleKind k) => switch (k) {
  RuleKind.local => t.aboutLocal,
  RuleKind.remote => t.aboutRemote,
  RuleKind.block => t.aboutBlock,
  RuleKind.slow => t.aboutSlow,
  RuleKind.noCache => t.aboutNoCache,
  RuleKind.header => t.aboutHeader,
  RuleKind.body => t.aboutBody,
  RuleKind.script => t.aboutScript,
  RuleKind.pause => t.aboutBreakpoint,
};

IconData _icon(RuleKind k) => switch (k) {
  RuleKind.local => CupertinoIcons.doc,
  RuleKind.remote => CupertinoIcons.arrow_turn_up_right,
  RuleKind.block => CupertinoIcons.nosign,
  RuleKind.slow => CupertinoIcons.timer,
  RuleKind.noCache => CupertinoIcons.arrow_clockwise,
  RuleKind.header => CupertinoIcons.list_bullet,
  RuleKind.body => CupertinoIcons.pencil,
  RuleKind.script => CupertinoIcons.chevron_left_slash_chevron_right,
  RuleKind.pause => CupertinoIcons.pause_circle,
};

/// Opens the list of rules, with [add] as a new one at its end.
Future<void> showRules(BuildContext context, EngineSession session, {Rule? add}) async {
  final client = session.client;
  if (client == null) return;
  try {
    final rules = await client.rules();
    if (!context.mounted) return;
    if (add != null) _RulesSheetState._shown?._add(add); // joins those being edited
    await showSheet<void>(
      context,
      kind: 'rules',
      dismissible: false,
      builder: (_) => RulesSheet(
        rules: [...rules, ?add],
        start: add == null ? 0 : rules.length,
        save: (r) => session.connected.saveRules(r),
      ),
    );
  } on IOException {
    // The session reports a lost engine.
  }
}

class RulesSheet extends StatefulWidget {
  const RulesSheet({super.key, required this.rules, required this.save, this.start = 0});

  final List<Rule> rules;
  final int start;
  final Future<void> Function(List<Rule>) save;

  @override
  State<RulesSheet> createState() => _RulesSheetState();
}

class _RulesSheetState extends State<RulesSheet> {
  late final List<Rule> _rules = widget.rules;
  late int _at = widget.start;
  String _error = '';

  bool _busy = false;

  /// The one on screen. There is at most one.
  static _RulesSheetState? _shown;

  @override
  void initState() {
    super.initState();
    _shown = this;
  }

  @override
  void dispose() {
    if (_shown == this) _shown = null;
    super.dispose();
  }

  Future<void> _save() async {
    final gone = AppLocalizations.of(context).goneNow;
    setState(() => _busy = true);
    try {
      await widget.save(_rules);
      if (mounted) closeSheet(context);
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IOException {
      if (mounted) setState(() => _error = gone); // what was typed stays
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _add(Rule r) => setState(() {
    _rules.add(r);
    _at = _rules.length - 1;
  });

  void _move(int by) => setState(() {
    final r = _rules.removeAt(_at);
    _rules.insert(_at += by, r);
  });

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final rule = _at < _rules.length ? _rules[_at] : null;
    Widget tool(String tip, IconData icon, VoidCallback? run) =>
        IconButton(tooltip: tip, icon: Icon(icon, size: 15), onPressed: run);
    return Sheet(
      title: t.rules,
      width: 860,
      height: 640,
      error: _error,
      actions: [
        TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
        FilledButton(onPressed: _busy ? null : () => unawaited(_save()), child: Text(t.save)),
      ],
      child: _rules.isEmpty
          ? _Kinds(onPick: (k) => _add(Rule(kind: k)))
          : Row(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Container(
                  width: 268,
                  decoration: BoxDecoration(
                    border: Border(right: BorderSide(color: p.line)),
                  ),
                  child: Column(
                    children: [
                      Expanded(
                        child: ListView.builder(
                          padding: const EdgeInsets.all(6),
                          itemCount: _rules.length,
                          itemBuilder: (_, i) => _entry(p, i),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.fromLTRB(10, 6, 10, 8),
                        child: Row(
                          children: [
                            MenuAnchor(
                              menuChildren: [
                                for (final k in RuleKind.values)
                                  MenuItemButton(
                                    onPressed: () => _add(Rule(kind: k)),
                                    child: Text(ruleName(t, k)),
                                  ),
                              ],
                              builder: (_, menu, _) =>
                                  tool(t.newRule, CupertinoIcons.plus, () => menu.isOpen ? menu.close() : menu.open()),
                            ),
                            const Spacer(),
                            tool(t.moveUp, CupertinoIcons.arrow_up, _at > 0 && rule != null ? () => _move(-1) : null),
                            tool(
                              t.moveDown,
                              CupertinoIcons.arrow_down,
                              _at + 1 < _rules.length ? () => _move(1) : null,
                            ),
                            tool(
                              t.delete,
                              CupertinoIcons.trash,
                              rule == null
                                  ? null
                                  : () => setState(() {
                                      _rules.removeAt(_at);
                                      if (_at > 0 && _at >= _rules.length) _at--;
                                    }),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
                Expanded(
                  child: rule == null
                      ? const SizedBox()
                      : _RuleForm(key: ObjectKey(rule), rule: rule, changed: () => setState(() => _error = '')),
                ),
              ],
            ),
    );
  }

  Widget _entry(Palette p, int i) {
    final t = AppLocalizations.of(context), r = _rules[i], selected = i == _at;
    final named = r.name.isNotEmpty || r.url.isNotEmpty;
    final title = r.name.isNotEmpty
        ? r.name
        : named
        ? r.url
        : ruleName(t, r.kind);
    return Material(
      color: selected ? p.selection : Colors.transparent,
      borderRadius: Sizes.radius,
      child: InkWell(
        borderRadius: Sizes.radius,
        hoverColor: p.hover,
        onTap: () => setState(() => _at = i),
        child: SizedBox(
          height: 44,
          child: Row(
            children: [
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: selected
                            ? p.onSelection
                            : r.on
                            ? p.ink
                            : p.faint,
                      ),
                    ),
                    if (named)
                      Text(
                        ruleName(t, r.kind),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Type.caption.copyWith(color: selected ? p.faintOnSelection : p.faint),
                      ),
                  ],
                ),
              ),
              SizedBox(
                width: 34,
                child: FittedBox(
                  child: Semantics(
                    label: title,
                    child: Switch(value: r.on, onChanged: (v) => setState(() => r.on = v)),
                  ),
                ),
              ),
              const SizedBox(width: 8),
            ],
          ),
        ),
      ),
    );
  }
}

/// What a rule can do, in two columns. Takes the whole window while there is no
/// rule yet.
class _Kinds extends StatelessWidget {
  const _Kinds({required this.onPick});

  final void Function(RuleKind) onPick;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    Widget kind(RuleKind k) => Material(
      color: p.raised,
      borderRadius: Sizes.radius,
      child: InkWell(
        borderRadius: Sizes.radius,
        hoverColor: p.hover,
        onTap: () => onPick(k),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            children: [
              Icon(_icon(k), size: 18, color: p.faint),
              const SizedBox(width: 14),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(ruleName(t, k)),
                    const SizedBox(height: 2),
                    Text(_about(t, k), style: Type.small.copyWith(color: p.faint)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    const kinds = RuleKind.values;
    return ListView(
      padding: const EdgeInsets.all(20),
      children: [
        Text(t.rulesEmpty, style: TextStyle(color: p.faint)),
        const SizedBox(height: 14),
        for (var i = 0; i < kinds.length; i += 2)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: kind(kinds[i])),
                  const SizedBox(width: 10),
                  Expanded(child: i + 1 < kinds.length ? kind(kinds[i + 1]) : const SizedBox()),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _RuleForm extends StatefulWidget {
  const _RuleForm({super.key, required this.rule, required this.changed});

  final Rule rule;
  final VoidCallback changed;

  @override
  State<_RuleForm> createState() => _RuleFormState();
}

class _RuleFormState extends State<_RuleForm> {
  late final Rule r = widget.rule;
  late final _name = TextEditingController(text: r.name);
  late final _method = TextEditingController(text: r.method);
  late final _url = TextEditingController(text: r.url);
  late final _file = TextEditingController(text: r.file);
  late final _status = TextEditingController(text: r.status == 0 ? '' : '${r.status}');
  late final _type = TextEditingController(text: r.type);
  late final _field = TextEditingController(text: r.field);
  late final _value = TextEditingController(text: r.value);
  late final _to = TextEditingController(text: r.to);
  late final _delay = TextEditingController(text: r.delay == 0 ? '' : '${r.delay}');
  late final _find = TextEditingController(text: r.find);
  late final _script = TextEditingController(text: r.script);
  late final _rate = TextEditingController(text: r.rate == 0 ? '' : '${r.rate}');

  @override
  void dispose() {
    for (final c in [_name, _method, _url, _file, _status, _type, _field, _value, _to, _delay, _rate, _find, _script]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _pick() async {
    final path = await pickFile();
    if (path == null || !mounted) return;
    _file.text = r.file = path;
    widget.changed();
  }

  /// Tab indents a script instead of leaving it, which Shift-Tab still does.
  void _indent() {
    final at = _script.selection;
    if (!at.isValid) return;
    _script.value = TextEditingValue(
      text: _script.text.replaceRange(at.start, at.end, '  '),
      selection: TextSelection.collapsed(offset: at.start + 2),
    );
    r.script = _script.text; // onChanged is only called for what is typed
    widget.changed();
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    Widget field(
      String label,
      TextEditingController c,
      void Function(String) set, {
      String hint = '',
      bool mono = false,
      bool fill = false,
      bool exact = false,
    }) => Field(
      label: label,
      controller: c,
      fill: fill,
      hint: hint,
      mono: mono,
      onChanged: (v) {
        set(exact ? v : v.trim());
        widget.changed();
      },
    );
    void choose(VoidCallback f) {
      setState(f);
      widget.changed();
    }

    // What is not a number becomes one that the engine refuses, so that it says so.
    int number(String v) => v.isEmpty ? 0 : int.tryParse(v) ?? -1;
    Widget note(String text) => Padding(
      padding: const EdgeInsets.only(top: 8),
      child: Text(text, style: Type.small.copyWith(color: Palette.of(context).faint)),
    );

    const gap = SizedBox(height: 12), space = SizedBox(width: 10);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
      children: [
        field(t.ruleName, _name, (v) => r.name = v),
        gap,
        Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            SizedBox(
              width: 120,
              child: field(t.method, _method, (v) => r.method = v.toUpperCase(), hint: t.ruleMethod),
            ),
            space,
            Expanded(
              child: field(t.ruleUrl, _url, (v) => r.url = v, hint: 'https://api.example.com/users*', mono: true),
            ),
          ],
        ),
        gap,
        ...switch (r.kind) {
          RuleKind.local => [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Expanded(child: field(hasFileDialogs ? t.file : t.openFile, _file, (v) => r.file = v, mono: true)),
                if (hasFileDialogs) ...[space, TextButton(onPressed: () => unawaited(_pick()), child: Text(t.choose))],
              ],
            ),
            gap,
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                SizedBox(width: 120, child: field(t.statusCode, _status, (v) => r.status = number(v), hint: '200')),
                space,
                Expanded(child: field(t.contentType, _type, (v) => r.type = v, hint: t.byFile)),
              ],
            ),
          ],
          RuleKind.remote => [
            field(t.newAddress, _to, (v) => r.to = v, hint: 'http://localhost:3000', mono: true),
            note(t.remoteHelp),
          ],
          RuleKind.block => [
            Align(
              alignment: Alignment.centerLeft,
              child: SizedBox(
                width: 120,
                child: field(t.statusCode, _status, (v) => r.status = number(v), hint: '403'),
              ),
            ),
            note(t.blockHelp),
          ],
          RuleKind.slow => [
            Row(
              children: [
                Expanded(child: field(t.delayMs, _delay, (v) => r.delay = number(v), hint: '0')),
                space,
                Expanded(child: field(t.rateKbs, _rate, (v) => r.rate = number(v), hint: t.unlimited)),
              ],
            ),
          ],
          RuleKind.noCache => [note(t.noCacheHelp)],
          RuleKind.body => [
            Wrap(
              spacing: 12,
              runSpacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                Segments(
                  options: [(false, t.request), (true, t.response)],
                  selected: r.response,
                  onSelect: (v) => setState(() => r.response = v),
                ),
                Segments(
                  options: [(false, t.plainText), (true, t.regexp)],
                  selected: r.regexp,
                  onSelect: (v) => setState(() => r.regexp = v),
                ),
              ],
            ),
            gap,
            field(t.findText, _find, (v) => r.find = v, hint: t.wholeContent, mono: true, exact: true),
            gap,
            SizedBox(
              height: 140,
              child: field(t.replaceWith, _value, (v) => r.value = v, mono: true, fill: true, exact: true),
            ),
            note(t.bodyRuleHelp),
          ],
          RuleKind.script => [
            SizedBox(
              height: 300,
              child: CallbackShortcuts(
                bindings: {const SingleActivator(LogicalKeyboardKey.tab): _indent},
                child: field('JavaScript', _script, (v) => r.script = v, mono: true, fill: true, exact: true),
              ),
            ),
            note(t.scriptHelp),
          ],
          RuleKind.pause => [
            Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [('request', t.request), ('response', t.response), ('both', t.both)],
                selected: r.op,
                onSelect: (v) => setState(() => r.op = v),
              ),
            ),
            note(t.breakpointHelp),
          ],
          RuleKind.header => [
            Wrap(
              spacing: 16,
              runSpacing: 12,
              children: [
                Segments(
                  options: [(false, t.request), (true, t.response)],
                  selected: r.response,
                  onSelect: (v) => choose(() => r.response = v),
                ),
                Segments(
                  options: [('set', t.opSet), ('add', t.opAdd), ('remove', t.opRemove)],
                  selected: r.op,
                  onSelect: (v) => choose(() => r.op = v),
                ),
              ],
            ),
            gap,
            field(t.fieldName, _field, (v) => r.field = v, hint: 'Authorization', mono: true),
            if (r.op != 'remove') ...[gap, field(t.fieldValue, _value, (v) => r.value = v, mono: true)],
          ],
        },
      ],
    );
  }
}
