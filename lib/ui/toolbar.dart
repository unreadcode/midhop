import 'dart:async';

import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'segments.dart';

class Toolbar extends StatefulWidget {
  const Toolbar({super.key, required this.session});

  final EngineSession session;

  @override
  State<Toolbar> createState() => _ToolbarState();
}

class _ToolbarState extends State<Toolbar> {
  late final _query = TextEditingController(text: widget.session.filter.query);
  Timer? _typing;

  @override
  void didUpdateWidget(Toolbar old) {
    super.didUpdateWidget(old);
    // "Show all requests" resets the filter from outside.
    if (_typing == null && _query.text != widget.session.filter.query) _query.text = widget.session.filter.query;
  }

  @override
  void dispose() {
    _typing?.cancel();
    _query.dispose();
    super.dispose();
  }

  void _typed(String text) {
    _typing?.cancel();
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
      padding: const EdgeInsets.symmetric(horizontal: Sizes.gap),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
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
                constraints: const BoxConstraints(maxWidth: 320),
                child: TextField(
                  controller: _query,
                  onChanged: _typed,
                  style: Type.body,
                  decoration: InputDecoration(
                    isDense: true,
                    filled: true,
                    fillColor: p.sheet,
                    hintText: t.filterHint,
                    hintStyle: Type.body.copyWith(color: p.faint),
                    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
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
            icon: const Icon(Icons.delete_outline, size: 18),
            onPressed: s.hostTotal == 0 && s.total == 0 ? null : s.clear,
          ),
        ],
      ),
    );
  }
}
