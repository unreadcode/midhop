import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/condition.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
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
    final s = widget.session, p = Palette.of(context), lines = s.conditions;
    // Several changes may come before the next build, so each one starts from
    // what is there now.
    void replace(int id, List<Condition> Function(Condition old) by) => s.setConditions([
      for (final c in s.conditions)
        if (c.id == id) ...by(c) else c,
    ]);
    return Column(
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
                      onAdd: () {
                        final added = Condition();
                        _added = added.id;
                        replace(c.id, (old) => [old, added]);
                      },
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
            padding: const EdgeInsets.only(left: 30, top: 4),
            child: Text(
              s.filterError,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: Type.small.copyWith(color: p.danger),
            ),
          ),
      ],
    );
  }
}

const _gap = 6.0;

class _Line extends StatefulWidget {
  const _Line({
    required this.session,
    required this.condition,
    required this.focus,
    required this.autofocus,
    required this.onChange,
    required this.onAdd,
    required this.onRemove,
    required this.onDone,
  });

  final EngineSession session;
  final Condition condition;
  final FocusNode? focus;
  final bool autofocus;
  final ValueChanged<Condition> onChange;
  final VoidCallback onAdd, onDone;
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
    Widget button(String tip, IconData icon, VoidCallback? run) => IconButton(
      tooltip: tip,
      constraints: const BoxConstraints.tightFor(width: 26, height: Sizes.control),
      padding: EdgeInsets.zero,
      icon: Icon(icon, size: 15, color: run == null ? p.line : p.faint),
      onPressed: run,
    );
    return LayoutBuilder(
      builder: (context, box) {
        final width = box.maxWidth < 480 ? 88.0 : 118.0;
        return Row(
          children: [
            SizedBox(
              width: 24,
              height: Sizes.control,
              child: Tooltip(
                message: t.conditionOn,
                child: Checkbox(
                  value: c.on,
                  activeColor: p.accent,
                  checkColor: p.onAccent,
                  side: BorderSide(color: p.faint),
                  shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(4))),
                  materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  onChanged: (on) => widget.onChange(_now.copyWith(on: on)),
                ),
              ),
            ),
            const SizedBox(width: 6),
            Expanded(
              child: DecoratedBox(
                decoration: BoxDecoration(color: p.chrome, borderRadius: Sizes.radius),
                child: Opacity(
                  opacity: c.on ? 1 : .55,
                  child: Row(
                    children: [
                      _Choice(
                        width: width,
                        tooltip: t.conditionField,
                        value: c.field,
                        options: [for (final f in FilterField.values) (f, _fieldName(t, f))],
                        onChoose: (f) => widget.onChange(_now.about(f)),
                      ),
                      _Choice(
                        width: width,
                        tooltip: t.conditionOp,
                        value: c.op,
                        options: [for (final o in c.field.kind.ops) (o, _opName(t, o, c.field.kind))],
                        onChoose: (o) => widget.onChange(_now.copyWith(op: o)),
                      ),
                      if (c.field.kind == Kind.state)
                        Expanded(
                          child: Align(
                            alignment: Alignment.centerLeft,
                            child: _Choice(
                              width: 140,
                              tooltip: t.conditionValue,
                              value: c.value,
                              options: [for (final v in states) (v, _stateName(t, v))],
                              onChoose: (v) => widget.onChange(c.copyWith(value: v)),
                            ),
                          ),
                        )
                      else
                        Expanded(child: _field(t, p, c)),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 4),
            button(t.removeCondition, CupertinoIcons.minus_circle, widget.onRemove),
            button(t.addCondition, CupertinoIcons.plus_circle, () {
              _apply();
              widget.onAdd();
            }),
          ],
        );
      },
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
              contentPadding: const EdgeInsets.symmetric(horizontal: 8, vertical: 7),
              suffixIcon: c.field.kind == Kind.text ? _case(t, p, c) : null,
              suffixIconConstraints: const BoxConstraints(maxWidth: 34, maxHeight: Sizes.control),
              enabledBorder: const OutlineInputBorder(
                borderRadius: Sizes.radius,
                borderSide: BorderSide(color: Colors.transparent),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: Sizes.radius,
                borderSide: BorderSide(color: p.accent, width: 2),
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
          color: c.matchCase ? p.selection : Colors.transparent,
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
          color: p.sheet,
          shape: RoundedRectangleBorder(
            borderRadius: Sizes.radius,
            side: BorderSide(color: p.line),
          ),
          clipBehavior: Clip.antiAlias,
          child: SizedBox(
            width: width.clamp(0, 420),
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
                      child: Text(_offers[i], maxLines: 1, overflow: TextOverflow.ellipsis),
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

/// A menu to choose one of several values from.
class _Choice<T> extends StatelessWidget {
  const _Choice({
    required this.width,
    required this.tooltip,
    required this.value,
    required this.options,
    required this.onChoose,
  });

  final double width;
  final String tooltip;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChoose;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return MenuAnchor(
      consumeOutsideTap: true,
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        for (final (v, name) in options)
          MenuItemButton(
            onPressed: () => onChoose(v),
            trailingIcon: v == value ? Icon(CupertinoIcons.checkmark, size: 12, color: p.accent) : null,
            child: Text(name),
          ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          child: Material(
            type: MaterialType.transparency,
            child: InkWell(
              onTap: () => menu.isOpen ? menu.close() : menu.open(),
              hoverColor: p.hover,
              borderRadius: Sizes.radius,
              mouseCursor: SystemMouseCursors.basic,
              child: SizedBox(
                width: width,
                height: Sizes.control,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          options.where((o) => o.$1 == value).firstOrNull?.$2 ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(CupertinoIcons.chevron_down, size: 9, color: p.faint),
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

String _fieldName(AppLocalizations t, FilterField f) => switch (f) {
  FilterField.summary => t.fieldSummary,
  FilterField.url => t.address,
  FilterField.host => t.fieldHost,
  FilterField.path => t.fieldPath,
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
