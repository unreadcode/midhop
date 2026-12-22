import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/session.dart';
import '../engine/suggest.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';

/// The filter field of the list. It offers the conditions it understands, the
/// known hosts and programs, and what was searched for before.
class QueryField extends StatefulWidget {
  const QueryField({super.key, required this.session, required this.focus, required this.onDone});

  final EngineSession session;
  final FocusNode focus;

  /// The user is done here and wants to go to the list.
  final VoidCallback onDone;

  @override
  State<QueryField> createState() => _QueryFieldState();
}

class _QueryFieldState extends State<QueryField> {
  late final _query = TextEditingController(text: widget.session.filter.query);
  final _panel = OverlayPortalController();
  final _link = LayerLink();
  Timer? _typing;
  List<Suggestion> _offers = const [];
  int _at = -1;

  static const _row = 26.0;

  @override
  void initState() {
    super.initState();
    widget.focus.addListener(_focused);
    _query.addListener(_composed);
  }

  bool get _composing => _query.value.composing.isValid;

  /// An input method may end without changing the text.
  void _composed() {
    if (!_composing && _typing == null && widget.focus.hasFocus && _query.text != widget.session.filter.query) {
      _typing = Timer(const Duration(milliseconds: 150), _apply);
    }
  }

  @override
  void didUpdateWidget(QueryField old) {
    super.didUpdateWidget(old);
    // Other places change the filter, too.
    if (_typing == null && !_composing && _query.text != widget.session.filter.query) {
      _query.text = widget.session.filter.query;
    }
  }

  @override
  void dispose() {
    widget.focus.removeListener(_focused);
    _typing?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _focused() {
    if (widget.focus.hasFocus) {
      _offer();
    } else {
      _close();
      if (_typing == null) widget.session.prefs.remember(_query.text);
    }
  }

  void _offer() {
    final cursor = _query.selection.isCollapsed ? _query.selection.baseOffset : -1;
    final offers = suggest(_query.text, cursor, groups: widget.session.names, recent: widget.session.prefs.recent);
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
    // What an input method has not finished is not a filter yet.
    _typing = _composing ? null : Timer(const Duration(milliseconds: 150), _apply);
    _offer();
  }

  void _apply() {
    _typing?.cancel();
    _typing = null;
    if (widget.session.filter.query != _query.text) {
      widget.session.setFilter(widget.session.filter.copyWith(query: _query.text));
    }
  }

  void _clear() {
    _query.clear();
    _apply();
    _offer();
  }

  void _take(Suggestion s) {
    if (s.recent) {
      _query.value = TextEditingValue(
        text: s.text,
        selection: TextSelection.collapsed(offset: s.text.length),
      );
    } else {
      final text = _query.text, cursor = _query.selection.isValid ? _query.selection.end : text.length;
      final from = wordStart(text, cursor), rest = text.substring(wordEnd(text, cursor));
      // A condition with its value is complete.
      final word = s.field != null || rest.startsWith(' ') ? s.text : '${s.text} ';
      _query.value = TextEditingValue(
        text: text.substring(0, from) + word + rest,
        selection: TextSelection.collapsed(offset: from + word.length),
      );
    }
    widget.focus.requestFocus();
    _typed();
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
      case LogicalKeyboardKey.tab when _offers.isNotEmpty && _query.text.isNotEmpty:
        _take(_offers[_at < 0 ? 0 : _at]);
      case LogicalKeyboardKey.enter || LogicalKeyboardKey.numpadEnter:
        if (_at >= 0) {
          _take(_offers[_at]);
        } else {
          _apply();
          widget.onDone();
        }
      case LogicalKeyboardKey.escape:
        if (_offers.isNotEmpty && _query.text.isNotEmpty) {
          _close();
        } else if (_query.text.isNotEmpty) {
          _clear();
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
    final t = AppLocalizations.of(context), p = Palette.of(context);
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: Sizes.radius,
      borderSide: BorderSide(color: color, width: width),
    );
    return LayoutBuilder(
      builder: (context, box) => CompositedTransformTarget(
        link: _link,
        child: OverlayPortal(
          controller: _panel,
          overlayChildBuilder: (_) => _suggestions(t, p, box.maxWidth),
          child: Focus(
            canRequestFocus: false,
            skipTraversal: true,
            onKeyEvent: _key,
            child: TextField(
              controller: _query,
              focusNode: widget.focus,
              onChanged: (_) => _typed(),
              onTap: _offer,
              // A click on a suggestion must not take the focus away first.
              groupId: this,
              style: Type.body,
              decoration: InputDecoration(
                isDense: true,
                filled: true,
                fillColor: p.chrome,
                hintText: t.filterHint,
                hintStyle: Type.body.copyWith(color: p.faint),
                hintMaxLines: 1,
                contentPadding: const EdgeInsets.symmetric(vertical: 7),
                prefixIcon: Icon(CupertinoIcons.search, size: 14, color: p.faint),
                prefixIconConstraints: const BoxConstraints(minWidth: 30),
                suffixIcon: _query.text.isEmpty
                    ? null
                    : IconButton(
                        tooltip: t.clearFilter,
                        icon: Icon(CupertinoIcons.xmark_circle_fill, size: 14, color: p.faint),
                        onPressed: _clear,
                      ),
                suffixIconConstraints: const BoxConstraints(maxWidth: 28, maxHeight: Sizes.control),
                enabledBorder: border(Colors.transparent, 1),
                focusedBorder: border(p.accent, 2),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _suggestions(AppLocalizations t, Palette p, double width) => CompositedTransformFollower(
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
            width: width,
            height: _row * _offers.length.clamp(1, 14) + 8,
            child: ListView.builder(
              padding: const EdgeInsets.all(4),
              itemExtent: _row,
              itemCount: _offers.length,
              itemBuilder: (_, i) => _suggestion(t, p, i),
            ),
          ),
        ),
      ),
    ),
  );

  Widget _suggestion(AppLocalizations t, Palette p, int i) {
    final s = _offers[i];
    return Material(
      color: i == _at ? p.selection : Colors.transparent,
      borderRadius: Sizes.innerRadius,
      child: InkWell(
        canRequestFocus: false,
        borderRadius: Sizes.innerRadius,
        hoverColor: p.hover,
        onTap: () => _take(s),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              if (s.recent) ...[Icon(CupertinoIcons.clock, size: 12, color: p.faint), const SizedBox(width: 6)],
              if (s.field == null)
                Expanded(child: Text(s.text, maxLines: 1, overflow: TextOverflow.ellipsis))
              else ...[
                SizedBox(width: 70, child: Text(s.text, maxLines: 1)),
                Expanded(
                  child: Text(
                    _help(t, s.field!),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.small.copyWith(color: p.faint),
                  ),
                ),
              ],
            ],
          ),
        ),
      ),
    );
  }

  static String _help(AppLocalizations t, Field f) => switch (f) {
    Field.host => t.helpHost,
    Field.path => t.helpPath,
    Field.status => t.helpStatus,
    Field.method => t.helpMethod,
    Field.type => t.helpType,
    Field.app => t.helpApp,
    Field.size => t.helpSize,
    Field.time => t.helpTime,
    Field.body => t.helpBody,
    Field.header => t.helpHeader,
    Field.is_ => t.helpIs,
    Field.proto => t.helpProto,
    Field.url => t.helpUrl,
  };
}
