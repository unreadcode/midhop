import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'body_view.dart';
import 'palette.dart';

/// The messages of a WebSocket or an event stream, and the chosen one below.
class MessagesView extends StatefulWidget {
  const MessagesView({super.key, required this.session, required this.id, required this.running});

  final EngineSession session;
  final int id;
  final bool running;

  @override
  State<MessagesView> createState() => _MessagesViewState();
}

class _MessagesViewState extends State<MessagesView> {
  static const _page = 50;

  final _pages = <int, List<Message>>{};
  final _wanted = <int>{};
  int _total = 0, _tick = -1;
  bool _loading = false, _loaded = false, _wasRunning = true;
  int? _chosen;

  @override
  void initState() {
    super.initState();
    _want(0);
  }

  @override
  void didUpdateWidget(MessagesView old) {
    super.didUpdateWidget(old);
    if ((widget.running || _wasRunning) && _tick != widget.session.tick) {
      _want(_total ~/ _page); // where new ones appear
    }
    _wasRunning = widget.running;
  }

  void _want(int page) {
    _wanted.add(page);
    if (!_loading) unawaited(_load());
  }

  Future<void> _load() async {
    _loading = true;
    try {
      while (_wanted.isNotEmpty && mounted) {
        final page = _wanted.last;
        _wanted.remove(page);
        _tick = widget.session.tick;
        final client = widget.session.client;
        if (client == null) return;
        final (total, got) = await client.messages(widget.id, offset: page * _page, limit: _page);
        if (!mounted) return;
        setState(() {
          _total = total;
          _loaded = true;
          _pages[page] = got;
          if (_pages.length > 20) _pages.removeWhere((k, _) => (k - page).abs() > 5);
        });
      }
    } on EngineError {
      if (mounted) setState(() => _loaded = true); // no longer stored
    } on IOException {
      // The session reports a lost engine.
    } finally {
      _loading = false;
    }
  }

  Message? _message(int i) {
    final page = _pages[i ~/ _page];
    if (page == null || i % _page >= page.length) {
      // Building must not change the state.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _want(i ~/ _page);
      });
      return null;
    }
    return page[i % _page];
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), chosen = _chosen;
    if (_total == 0) {
      return Center(
        child: Text(_loaded ? t.noMessages : '', style: TextStyle(color: p.faint)),
      );
    }
    final open = chosen == null ? null : _message(chosen);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: ListView.builder(
            padding: const EdgeInsets.all(4),
            itemExtent: Sizes.control,
            itemCount: _total,
            itemBuilder: (_, i) {
              final m = _message(i);
              return m == null
                  ? const SizedBox()
                  : _Line(
                      message: m,
                      selected: i == chosen,
                      onTap: () => setState(() => _chosen = i == chosen ? null : i),
                    );
            },
          ),
        ),
        if (open != null)
          Expanded(
            child: Container(
              decoration: BoxDecoration(
                border: Border(top: BorderSide(color: p.line)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (open.size > open.data.length)
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Text(t.partKB(formatSize(open.size)), style: Type.small.copyWith(color: p.warning)),
                    ),
                  Expanded(
                    child: BodyView(
                      key: ValueKey(chosen),
                      info: BodyInfo(size: open.size, stored: open.size),
                      data: BodyData(open.data, ''),
                      header: '',
                      running: false,
                      wrap: widget.session.prefs.wrap,
                    ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

class _Line extends StatelessWidget {
  const _Line({required this.message, required this.selected, required this.onTap});

  final Message message;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), m = message;
    final faint = selected ? p.faintOnSelection : p.faint;
    final head = m.data.length > 400 ? m.data.sublist(0, 400) : m.data;
    final text = looksBinary(head) ? '' : utf8.decode(head, allowMalformed: true).replaceAll(RegExp(r'\s+'), ' ');
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? p.selection : Colors.transparent,
        borderRadius: Sizes.radius,
        child: InkWell(
          onTap: onTap,
          hoverColor: p.hover,
          borderRadius: Sizes.radius,
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8),
            child: Row(
              children: [
                if (m.opcode > 0) ...[
                  Icon(
                    m.fromClient ? CupertinoIcons.arrow_up : CupertinoIcons.arrow_down,
                    size: 12,
                    color: selected
                        ? p.onSelection
                        : m.fromClient
                        ? p.faint
                        : p.success,
                    semanticLabel: m.fromClient ? t.sent : t.received,
                  ),
                  const SizedBox(width: 8),
                ],
                Expanded(
                  child: Text.rich(
                    TextSpan(
                      children: [
                        // Plain text needs no name.
                        if (m.opcode != 1 && (m.opcode != 0 || m.event.isNotEmpty))
                          TextSpan(
                            text: '${m.kind}  ',
                            style: TextStyle(color: faint),
                          ),
                        TextSpan(text: text),
                      ],
                    ),
                    style: Type.mono.copyWith(height: 1.2, color: selected ? p.onSelection : null),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const SizedBox(width: 12),
                Text(formatSize(m.size), style: Type.small.merge(Type.figures).copyWith(color: faint)),
                SizedBox(
                  width: 72,
                  child: Text(
                    m.at.isNegative ? '' : formatTime(m.at),
                    textAlign: TextAlign.end,
                    style: Type.small.merge(Type.figures).copyWith(color: faint),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
