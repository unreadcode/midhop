import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'segments.dart';
import 'window.dart';

class Toolbar extends StatefulWidget {
  const Toolbar({super.key, required this.session});

  final EngineSession session;

  @override
  State<Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<Toolbar> {
  late final _query = TextEditingController(text: widget.session.filter.query);
  final _focus = FocusNode();
  Timer? _typing;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
  }

  bool _key(KeyEvent e) {
    final keys = HardwareKeyboard.instance;
    final command = defaultTargetPlatform == TargetPlatform.macOS ? keys.isMetaPressed : keys.isControlPressed;
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.keyF || !command) return false;
    _focus.requestFocus();
    _query.selection = TextSelection(baseOffset: 0, extentOffset: _query.text.length);
    return true;
  }

  @override
  void didUpdateWidget(Toolbar old) {
    super.didUpdateWidget(old);
    // "Show all requests" resets the filter from outside.
    if (_typing == null && _query.text != widget.session.filter.query) _query.text = widget.session.filter.query;
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    _typing?.cancel();
    _query.dispose();
    _focus.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _typing?.cancel();
    setState(() {}); // the clear button
    _typing = Timer(const Duration(milliseconds: 150), () {
      _typing = null;
      widget.session.setFilter(widget.session.filter.copyWith(query: text));
    });
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = AppLocalizations.of(context), p = Palette.of(context);
    OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
      borderRadius: Sizes.radius,
      borderSide: BorderSide(color: color, width: width),
    );
    return Container(
      height: Sizes.toolbar,
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: WindowBar(
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: Sizes.gap),
          child: Row(
            children: [
              Segments(
                options: [('', t.all), ('json', t.json), ('stream', t.streams), ('error', t.errors)],
                selected: s.filter.only,
                onSelect: (only) => s.setFilter(s.filter.copyWith(only: only)),
              ),
              const SizedBox(width: Sizes.gap),
              Expanded(
                child: Align(
                  alignment: Alignment.centerRight,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 280),
                    child: TextField(
                      controller: _query,
                      focusNode: _focus,
                      onChanged: _typed,
                      style: Type.body,
                      decoration: InputDecoration(
                        isDense: true,
                        filled: true,
                        fillColor: p.sheet,
                        hintText: t.filterHint,
                        hintStyle: Type.body.copyWith(color: p.faint),
                        contentPadding: const EdgeInsets.symmetric(vertical: 7),
                        prefixIcon: Icon(CupertinoIcons.search, size: 14, color: p.faint),
                        prefixIconConstraints: const BoxConstraints(minWidth: 30),
                        suffixIcon: _query.text.isEmpty
                            ? null
                            : IconButton(
                                tooltip: t.clearFilter,
                                icon: Icon(CupertinoIcons.xmark_circle_fill, size: 14, color: p.faint),
                                onPressed: () {
                                  _query.clear();
                                  _typed('');
                                },
                              ),
                        suffixIconConstraints: const BoxConstraints(maxWidth: 28, maxHeight: Sizes.control),
                        enabledBorder: border(p.line, 1),
                        focusedBorder: border(p.accent, 2),
                      ),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              IconButton(
                tooltip: t.clear,
                icon: const Icon(CupertinoIcons.trash, size: 16),
                onPressed: s.count <= s.filter.after ? null : s.clear,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
