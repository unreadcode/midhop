import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'body_view.dart';
import 'favorites.dart';
import 'palette.dart';
import 'sheet.dart';

/// What the page of a request does with the messages of its WebSocket.
class MessageTools {
  const MessageTools({required this.text, required this.ready, required this.keep});

  /// What is being written, which outlasts the connection.
  final TextEditingController text;

  /// Puts in the values of variables.
  final String Function(String text) ready;

  /// Keeps one with the request, if that is one for a WebSocket now.
  final void Function(String text)? keep;
}

/// The messages of a WebSocket or an event stream, and the chosen one below.
class MessagesView extends StatefulWidget {
  const MessagesView({
    super.key,
    required this.session,
    required this.id,
    required this.running,
    this.writable = false,
    this.tools,
  });

  final EngineSession session;
  final int id;
  final bool running;

  /// Messages can be sent from here.
  final bool writable;
  final MessageTools? tools;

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
  final _scroll = ScrollController(), _own = TextEditingController();
  TextEditingController get _text => widget.tools?.text ?? _own;

  /// The newest message stays in sight while one writes.
  bool _atEnd = true;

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

  @override
  void dispose() {
    _scroll.dispose();
    _own.dispose();
    super.dispose();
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
        if (widget.writable && _atEnd && total != _total) {
          WidgetsBinding.instance.addPostFrameCallback((_) {
            if (mounted && _scroll.hasClients) _scroll.jumpTo(_scroll.position.maxScrollExtent);
          });
        }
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
  Widget build(BuildContext context) => !widget.writable
      ? _list(context)
      : LayoutBuilder(
          builder: (context, box) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Expanded(
                child: NotificationListener<ScrollUpdateNotification>(
                  onNotification: (n) {
                    if (n.depth == 0) _atEnd = n.metrics.pixels >= n.metrics.maxScrollExtent - 4;
                    return false;
                  },
                  child: _list(context),
                ),
              ),
              _Writer(
                session: widget.session,
                id: widget.id,
                text: _text,
                tools: widget.tools,
                // Some of the list stays in sight.
                lines: ((box.maxHeight - 120) ~/ 20).clamp(1, 5),
              ),
            ],
          ),
        );

  Widget _list(BuildContext context) {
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
            controller: _scroll,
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
              // In a low window its text would have no room below the buttons.
              child: LayoutBuilder(
                builder: (_, box) => SingleChildScrollView(
                  child: SizedBox(
                    height: box.maxHeight < 110 ? 110 : box.maxHeight,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (widget.writable && open.fromClient && _textOf(open) != null)
                          Align(
                            alignment: Alignment.centerRight,
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(8, 4, 8, 0),
                              child: Wrap(
                                spacing: 6,
                                children: [
                                  if (widget.tools?.keep case final keep?)
                                    TextButton(onPressed: () => keep(_textOf(open)!), child: Text(t.saveMessage)),
                                  TextButton(onPressed: () => _text.text = _textOf(open)!, child: Text(t.editResend)),
                                ],
                              ),
                            ),
                          ),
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
              ),
            ),
          ),
      ],
    );
  }
}

/// The text of a message that can be sent again, or null.
String? _textOf(Message m) =>
    m.opcode != 1 || m.size == 0 || m.size > m.data.length ? null : utf8.decode(m.data, allowMalformed: true);

/// Where one writes messages.
class _Writer extends StatefulWidget {
  const _Writer({required this.session, required this.id, required this.text, required this.lines, this.tools});

  final EngineSession session;
  final int id;
  final TextEditingController text;
  final int lines;
  final MessageTools? tools;

  @override
  State<_Writer> createState() => _WriterState();
}

class _WriterState extends State<_Writer> {
  final _focus = FocusNode();
  List<String> _earlier = const [];
  String _error = '';
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    if (widget.session.reopened[widget.id] case final from?) unawaited(_loadEarlier(from));
  }

  @override
  void dispose() {
    _focus.dispose();
    super.dispose();
  }

  /// What was sent over the WebSocket that this one is a copy of.
  Future<void> _loadEarlier(int from) async {
    try {
      final (_, list) = await widget.session.connected.messages(from, offset: 0, limit: 200);
      final texts = {
        for (final m in list)
          if (m.fromClient) ?_textOf(m),
      };
      if (mounted) setState(() => _earlier = texts.take(20).toList());
    } on Exception {
      // It is only a help.
    }
  }

  Future<void> _try(Future<void> Function(EngineClient) work) async {
    if (_busy) return;
    final t = AppLocalizations.of(context);
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await work(widget.session.connected);
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e) ?? (e is IOException ? t.goneNow : null);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _send() => unawaited(
    _try((client) async {
      final text = widget.text.text;
      if (text.isEmpty) return;
      await client.sendMessage(widget.id, widget.tools?.ready(text) ?? text);
      if (mounted && widget.text.text == text) widget.text.clear();
    }),
  );

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    final enter = e.logicalKey == LogicalKeyboardKey.enter || e.logicalKey == LogicalKeyboardKey.numpadEnter;
    // Enter may also end the word that an input method is at.
    if (e is! KeyDownEvent ||
        !enter ||
        HardwareKeyboard.instance.isShiftPressed ||
        widget.text.value.isComposingRangeValid) {
      return KeyEventResult.ignored;
    }
    _send();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    return Container(
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: p.line)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_error.isNotEmpty)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Text(
                _error,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.small.copyWith(color: p.danger),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              if (_earlier.isNotEmpty)
                MenuAnchor(
                  consumeOutsideTap: true,
                  menuChildren: [
                    for (final text in _earlier)
                      MenuItemButton(
                        onPressed: () {
                          widget.text.text = text;
                          _focus.requestFocus();
                        },
                        child: ConstrainedBox(
                          constraints: const BoxConstraints(maxWidth: 420),
                          child: Text(
                            text.replaceAll(RegExp(r'\s+'), ' '),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Type.mono,
                          ),
                        ),
                      ),
                  ],
                  builder: (_, menu, _) => IconButton(
                    tooltip: t.earlierMessages,
                    icon: const Icon(CupertinoIcons.clock, size: 14),
                    onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                  ),
                ),
              Expanded(
                child: Focus(
                  onKeyEvent: _key,
                  child: TextField(
                    controller: widget.text,
                    focusNode: _focus,
                    minLines: 1,
                    maxLines: widget.lines,
                    style: Type.mono,
                    decoration: fieldDecoration(p, hint: t.messageHint, mono: true),
                  ),
                ),
              ),
              if (widget.tools?.keep case final keep?)
                ValueListenableBuilder(
                  valueListenable: widget.text,
                  builder: (_, typed, _) => IconButton(
                    tooltip: t.saveMessage,
                    icon: const Icon(CupertinoIcons.bookmark, size: 14),
                    onPressed: typed.text.trim().isEmpty ? null : () => keep(typed.text),
                  ),
                ),
              const SizedBox(width: 8),
              FilledButton(onPressed: _busy ? null : _send, child: Text(t.send)),
              IconButton(
                tooltip: t.disconnect,
                icon: const Icon(CupertinoIcons.xmark, size: 13),
                onPressed: _busy ? null : () => unawaited(_try((client) => client.closeSocket(widget.id))),
              ),
            ],
          ),
        ],
      ),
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
                if (m.call?.fault case final fault?) ...[
                  Tooltip(
                    message: [
                      fault.partial ? t.partlyFailed : t.failed,
                      for (final e in fault.errors)
                        if (e.message.isNotEmpty) e.message,
                      if (fault.count > fault.errors.length) t.moreFaults(fault.count - fault.errors.length),
                    ].join('\n'),
                    child: Icon(
                      CupertinoIcons.exclamationmark_circle,
                      size: 14,
                      color: selected
                          ? p.onSelection
                          : fault.partial
                          ? p.warning
                          : p.danger,
                    ),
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
                        if (m.call case final call?) ...[
                          TextSpan(
                            text: '${call.type}  ',
                            style: TextStyle(color: faint),
                          ),
                          if (call.name.isNotEmpty) TextSpan(text: '${call.name}  ', style: Type.strong),
                          // Many clients use long random ones; the start tells them apart.
                          if (call.id.isNotEmpty)
                            TextSpan(
                              text: '#${call.id.length > 8 ? '${call.id.substring(0, 8)}…' : call.id}  ',
                              style: TextStyle(color: faint),
                            ),
                        ],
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
