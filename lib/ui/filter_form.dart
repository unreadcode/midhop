import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/condition.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'palette.dart';

/// The conditions for the list, one per line. There is always at least one
/// line, so that the user can just start typing.
class FilterForm extends StatefulWidget {
  const FilterForm({super.key, required this.session, required this.focus, required this.onDone});

  final EngineSession session;

  /// Belongs to the value of the first line.
  final FocusNode focus;

  /// The user is done here and wants to go to the list.
  final VoidCallback onDone;

  @override
  State<FilterForm> createState() => _FilterFormState();
}

class _FilterFormState extends State<FilterForm> {
  /// The line that was just added, which gets the focus.
  int _added = 0;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), s = widget.session, p = Palette.of(context), lines = s.conditions;
    // Several changes may come before the next build, so each one starts from
    // what is there now.
    void replace(int id, List<Condition> Function(Condition old) by) => s.setConditions([
      for (final c in s.conditions)
        if (c.id == id) ...by(c) else c,
    ]);
    final blank = lines.length == 1 && lines[0].isBlank;
    return Container(
      padding: const EdgeInsets.fromLTRB(10, 8, 6, 4),
      decoration: BoxDecoration(
        color: p.band,
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          ConstrainedBox(
            // More lines than this scroll.
            constraints: BoxConstraints(
              maxHeight: (MediaQuery.sizeOf(context).height < 600 ? 2 : 5) * (Sizes.control + _gap),
            ),
            child: SingleChildScrollView(
              child: Column(
                children: [
                  for (final (i, c) in lines.indexed)
                    Padding(
                      key: ValueKey(c.id),
                      padding: EdgeInsets.only(top: i == 0 ? 0 : _gap),
                      child: _Line(
                        session: s,
                        condition: c,
                        focus: i == 0 ? widget.focus : null,
                        autofocus: c.id == _added,
                        onChange: (c) => replace(c.id, (_) => [c]),
                        onRemove: lines.length == 1 && c.isBlank ? null : () => replace(c.id, (_) => const []),
                        onDone: widget.onDone,
                      ),
                    ),
                ],
              ),
            ),
          ),
          if (s.filterError.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(left: 24, top: 4),
              child: Text(
                s.filterError,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.small.copyWith(color: p.danger),
              ),
            ),
          Row(
            children: [
              _Link(
                t.addCondition,
                icon: CupertinoIcons.plus,
                color: p.accent,
                onTap: () {
                  final added = Condition();
                  _added = added.id;
                  s.setConditions([...s.conditions, added]);
                },
              ),
              const Spacer(),
              if (!blank) _Link(t.clearConditions, color: p.faint, onTap: () => s.setConditions(const [])),
            ],
          ),
        ],
      ),
    );
  }
}

const _gap = 6.0;

/// Text that can be clicked.
class _Link extends StatelessWidget {
  const _Link(this.label, {this.icon, required this.color, required this.onTap});

  final String label;
  final IconData? icon;
  final Color color;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Semantics(
    button: true,
    child: InkWell(
      onTap: onTap,
      hoverColor: Palette.of(context).hover,
      borderRadius: Sizes.innerRadius,
      mouseCursor: SystemMouseCursors.basic,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 5),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (icon != null) ...[Icon(icon, size: 13, color: color), const SizedBox(width: 5)],
            Text(label, style: Type.small.copyWith(color: color)),
          ],
        ),
      ),
    ),
  );
}

class _Line extends StatefulWidget {
  const _Line({
    required this.session,
    required this.condition,
    required this.focus,
    required this.autofocus,
    required this.onChange,
    required this.onRemove,
    required this.onDone,
  });

  final EngineSession session;
  final Condition condition;
  final FocusNode? focus;
  final bool autofocus;
  final ValueChanged<Condition> onChange;
  final VoidCallback onDone;
  final VoidCallback? onRemove;

  @override
  State<_Line> createState() => _LineState();
}

class _LineState extends State<_Line> {
  late final _value = TextEditingController(text: widget.condition.value);
  final _own = FocusNode();
  final _panel = OverlayPortalController();
  final _link = LayerLink();
  Timer? _typing;
  bool _focused = false;
  List<String> _offers = const [];
  int _at = -1;

  static const _row = 26.0;

  FocusNode get _focus => widget.focus ?? _own;

  @override
  void initState() {
    super.initState();
    _value.addListener(_composed);
  }

  bool get _composing => _value.value.composing.isValid;

  /// An input method may end without changing the text.
  void _composed() {
    if (!_composing && _typing == null && _focused && _value.text != widget.condition.value) {
      _typing = Timer(const Duration(milliseconds: 150), _apply);
    }
  }

  @override
  void didUpdateWidget(_Line old) {
    super.didUpdateWidget(old);
    // Another field may have taken the value back.
    if (_typing == null && !_composing && _value.text != widget.condition.value) _value.text = widget.condition.value;
  }

  @override
  void dispose() {
    _typing?.cancel();
    _value.dispose();
    _own.dispose();
    super.dispose();
  }

  /// The condition with what was typed last.
  Condition get _now {
    _typing?.cancel();
    _typing = null;
    return _composing ? widget.condition : widget.condition.copyWith(value: _value.text);
  }

  void _apply() {
    final c = _now;
    if (c != widget.condition) widget.onChange(c);
  }

  void _focusChanged(bool has) {
    _focused = has;
    if (has) return _offer();
    _close();
    _apply();
    if (widget.condition.field.kind == Kind.text) widget.session.prefs.remember(_value.text);
  }

  void _offer() {
    final s = widget.session;
    final offers = suggest(widget.condition.field, _value.text, groups: s.names, recent: s.prefs.recent);
    setState(() {
      _offers = offers;
      _at = -1;
    });
    offers.isEmpty ? _panel.hide() : _panel.show();
  }

  void _close() {
    if (_panel.isShowing) _panel.hide();
    if (mounted) setState(() => _offers = const []);
  }

  void _typed() {
    _typing?.cancel();
    // What an input method has not finished is not a value yet.
    _typing = _composing ? null : Timer(const Duration(milliseconds: 150), _apply);
    _offer();
  }

  void _set(String text) {
    _value.value = TextEditingValue(
      text: text,
      selection: TextSelection.collapsed(offset: text.length),
    );
    _apply();
  }

  void _take(String text) {
    _set(text);
    _focus.requestFocus();
    _close();
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    // While an input method is composing, the keys belong to it.
    if (e is KeyUpEvent || _composing) return KeyEventResult.ignored;
    switch (e.logicalKey) {
      case LogicalKeyboardKey.arrowDown when _offers.isEmpty:
        widget.onDone();
      case LogicalKeyboardKey.arrowDown:
        setState(() => _at = (_at + 1) % _offers.length);
      case LogicalKeyboardKey.arrowUp when _offers.isNotEmpty:
        setState(() => _at = _at <= 0 ? _offers.length - 1 : _at - 1);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (_at >= 0) {
          _take(_offers[_at]);
        } else {
          _apply();
          widget.onDone();
        }
      case LogicalKeyboardKey.escape:
        if (_offers.isNotEmpty && _value.text.isNotEmpty) {
          _close();
        } else if (_value.text.isNotEmpty) {
          _set('');
          _offer();
        } else {
          widget.onDone();
        }
      default:
        return KeyEventResult.ignored;
    }
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), c = widget.condition;
    return SizedBox(
      height: Sizes.control,
      child: Row(
        children: [
          Tooltip(
            message: t.conditionOn,
            child: SizedBox(
              width: 18,
              child: Checkbox(
                value: c.on,
                onChanged: (on) => widget.onChange(_now.copyWith(on: on)),
              ),
            ),
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Opacity(
              opacity: c.on ? 1 : .55,
              child: Row(
                children: [
                  Choice(
                    filled: true,
                    width: 78,
                    tooltip: t.conditionField,
                    value: c.field,
                    options: [for (final f in FilterField.values) (f, _fieldName(t, f))],
                    onChoose: (f) => widget.onChange(_now.about(f)),
                  ),
                  const SizedBox(width: 5),
                  Choice(
                    filled: true,
                    width: 70,
                    tooltip: t.conditionOp,
                    value: c.op,
                    options: [for (final o in c.field.kind.ops) (o, _opName(t, o, c.field.kind))],
                    onChoose: (o) => widget.onChange(_now.copyWith(op: o)),
                  ),
                  const SizedBox(width: 5),
                  Expanded(
                    child: c.field.kind == Kind.state
                        ? Choice(
                            filled: true,
                            width: double.infinity,
                            tooltip: t.conditionValue,
                            value: c.value,
                            options: [for (final v in states) (v, _stateName(t, v))],
                            onChoose: (v) => widget.onChange(c.copyWith(value: v)),
                          )
                        : _field(t, p, c),
                  ),
                ],
              ),
            ),
          ),
          IconButton(
            tooltip: t.removeCondition,
            style: IconButton.styleFrom(fixedSize: const Size(24, 26)),
            icon: const Icon(CupertinoIcons.minus, size: 13),
            onPressed: widget.onRemove,
          ),
        ],
      ),
    );
  }

  Widget _field(AppLocalizations t, Palette p, Condition c) => LayoutBuilder(
    builder: (context, box) => CompositedTransformTarget(
      link: _link,
      child: OverlayPortal(
        controller: _panel,
        overlayChildBuilder: (_) => _suggestions(p, box.maxWidth),
        child: Focus(
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: _key,
          onFocusChange: _focusChanged,
          child: TextField(
            controller: _value,
            focusNode: _focus,
            autofocus: widget.autofocus,
            onChanged: (_) => _typed(),
            onTap: _offer,
            // A click on a suggestion must not take the focus away first.
            groupId: this,
            style: Type.body,
            decoration: InputDecoration(
              isDense: true,
              hintText: _hint(t, c),
              hintStyle: Type.body.copyWith(color: p.faint),
              hintMaxLines: 1,
              filled: true,
              fillColor: p.field,
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
              suffixIcon: c.field.kind == Kind.text && _value.text.isNotEmpty ? _case(t, p, c) : null,
              suffixIconConstraints: const BoxConstraints(maxWidth: 34, maxHeight: Sizes.control),
              enabledBorder: OutlineInputBorder(
                borderRadius: Sizes.radius,
                borderSide: BorderSide(color: p.edge),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: Sizes.radius,
                borderSide: BorderSide(color: p.accent),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _case(AppLocalizations t, Palette p, Condition c) => Padding(
    padding: const EdgeInsets.all(4),
    child: Tooltip(
      message: t.matchCase,
      child: Semantics(
        toggled: c.matchCase,
        button: true,
        child: Material(
          color: c.matchCase ? p.raised : Colors.transparent,
          borderRadius: Sizes.innerRadius,
          child: InkWell(
            canRequestFocus: false,
            mouseCursor: SystemMouseCursors.basic,
            borderRadius: Sizes.innerRadius,
            onTap: () => widget.onChange(_now.copyWith(matchCase: !c.matchCase)),
            child: SizedBox(
              width: 26,
              child: Center(
                child: Text('Aa', style: Type.small.copyWith(color: c.matchCase ? p.accent : p.faint)),
              ),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _suggestions(Palette p, double width) => CompositedTransformFollower(
    link: _link,
    targetAnchor: Alignment.bottomLeft,
    offset: const Offset(0, 4),
    child: Align(
      alignment: Alignment.topLeft,
      child: TextFieldTapRegion(
        groupId: this,
        child: Material(
          color: p.band,
          shape: RoundedRectangleBorder(
            borderRadius: Sizes.panel,
            side: BorderSide(color: p.edge),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: width.clamp(220, 420),
            height: _row * _offers.length.clamp(1, 10) + 8,
            child: ListView.builder(
              padding: const EdgeInsets.all(4),
              itemExtent: _row,
              itemCount: _offers.length,
              itemBuilder: (_, i) => Material(
                color: i == _at ? p.selection : Colors.transparent,
                borderRadius: Sizes.innerRadius,
                child: InkWell(
                  canRequestFocus: false,
                  borderRadius: Sizes.innerRadius,
                  hoverColor: p.hover,
                  onTap: () => _take(_offers[i]),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Align(
                      alignment: Alignment.centerLeft,
                      child: Text(
                        _offers[i],
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: i == _at ? p.onSelection : p.ink),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

String _fieldName(AppLocalizations t, FilterField f) => switch (f) {
  FilterField.summary => t.fieldSummary,
  FilterField.url => t.address,
  FilterField.host => t.fieldHost,
  FilterField.path => t.fieldPath,
  FilterField.operation => t.fieldOperation,
  FilterField.method => t.method,
  FilterField.status => t.fieldStatus,
  FilterField.app => t.fieldApp,
  FilterField.type => t.fieldType,
  FilterField.requestHeader => t.requestHeaders,
  FilterField.responseHeader => t.responseHeaders,
  FilterField.requestBody => t.fieldRequestBody,
  FilterField.responseBody => t.fieldResponseBody,
  FilterField.content => t.fieldContent,
  FilterField.size => t.size,
  FilterField.time => t.time,
  FilterField.proto => t.fieldProto,
  FilterField.state => t.fieldState,
};

String _opName(AppLocalizations t, Op o, Kind kind) => switch (o) {
  Op.contains => t.opContains,
  Op.containsNot => t.opContainsNot,
  Op.equals when kind == Kind.state => t.opIs,
  Op.equalsNot when kind == Kind.state => t.opIsNot,
  Op.equals => t.opEquals,
  Op.equalsNot => t.opEqualsNot,
  Op.starts => t.opStarts,
  Op.ends => t.opEnds,
  Op.like => t.opLike,
  Op.likeNot => t.opLikeNot,
  Op.matches => t.opMatches,
  Op.matchesNot => t.opMatchesNot,
  Op.greater => t.opGreater,
  Op.atLeast => t.opAtLeast,
  Op.less => t.opLess,
  Op.atMost => t.opAtMost,
};

String _stateName(AppLocalizations t, String state) => switch (state) {
  'marked' => t.stateMarked,
  'changed' => t.stateChanged,
  'running' => t.stateRunning,
  _ => t.stateError,
};

String _hint(AppLocalizations t, Condition c) => switch ((c.field, c.op)) {
  (FilterField.status, _) => t.hintStatus,
  (FilterField.size, _) => t.hintSize,
  (FilterField.time, _) => t.hintTime,
  (_, Op.like || Op.likeNot) => t.hintLike,
  (_, Op.matches || Op.matchesNot) => t.hintMatches,
  (FilterField.summary, _) => t.hintSummary,
  _ => t.hintValue,
};
