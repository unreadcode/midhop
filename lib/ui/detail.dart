import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'app_icon.dart';
import 'body_view.dart';
import 'breakpoint.dart';
import 'commands.dart';
import 'compose.dart';
import 'copy_button.dart';
import 'messages.dart';
import 'palette.dart';
import 'segments.dart';
import 'track.dart';
import 'window.dart';

enum _Tab { response, responseHeaders, request, requestHeaders, messages }

class DetailPane extends StatefulWidget {
  const DetailPane({super.key, required this.session, required this.id});

  final EngineSession session;
  final int id;

  @override
  State<DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<DetailPane> {
  // Kept while moving through the list.
  static _Tab _tab = _Tab.response;

  /// Whether streams open with the list of their messages.
  static bool _asMessages = true;

  Detail? _detail;
  BodyData? _request, _response;
  String _error = '';
  bool _loading = false, _again = false;
  int _tick = -1;

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    unawaited(_load());
  }

  /// The tabs as they are now, for the keys.
  List<_Tab> _tabs = const [];

  bool _key(KeyEvent e) {
    final i = tabOf(e);
    if (i == null || i >= _tabs.length || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    _show(_tabs[i]);
    return true;
  }

  void _show(_Tab tab) => setState(() {
    _tab = tab;
    // Streams remember which of their two views was wanted last.
    if (_tabs.contains(_Tab.messages) && (tab == _Tab.response || tab == _Tab.messages)) {
      _asMessages = tab == _Tab.messages;
    }
  });

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    super.dispose();
  }

  @override
  void didUpdateWidget(DetailPane old) {
    super.didUpdateWidget(old);
    if (old.id != widget.id || _tick != widget.session.tick && !(_detail?.done ?? false)) unawaited(_load());
  }

  Future<void> _load() async {
    if (_loading) {
      _again = true;
      return;
    }
    _loading = true;
    do {
      _again = false;
      _tick = widget.session.tick;
      final client = widget.session.client;
      if (client == null) break;
      try {
        // The last request stays on screen until the next one is here.
        final id = widget.id, before = _detail?.id == id ? _detail : null;
        final d = await client.record(id);
        final request = before?.request.stored == d.request.stored && _request != null
            ? _request
            : await _body(client, id, response: false, limit: shownLimit);
        // Loading all of a long response over and over while it grows costs too much.
        final whole = d.done == before?.done || (_response?.bytes.length ?? 0) < liveLimit;
        final response = before?.response.stored == d.response.stored && _response != null && whole
            ? _response
            : await _body(client, id, response: true, limit: d.done ? shownLimit : liveLimit);
        if (!mounted) return;
        if (widget.id != id) {
          _again = true;
          continue;
        }
        setState(() {
          _detail = d;
          _request = request;
          _response = response;
          _error = '';
        });
      } on EngineError catch (e) {
        if (!mounted) return;
        setState(() {
          _error = e.message;
          if (_detail?.id != widget.id) _detail = null;
        });
      } on IOException {
        // The session reports a lost engine.
      }
    } while (_again && mounted);
    _loading = false;
  }

  /// Old bodies make room for new ones, while the rest of the record stays.
  Future<BodyData> _body(EngineClient client, int id, {required bool response, required int limit}) async {
    try {
      return await client.body(id, response: response, limit: limit);
    } on EngineError catch (e) {
      return BodyData(Uint8List(0), '', problem: e.message);
    }
  }

  bool _isEventStream(String header) =>
      parseHeaders(header).any((h) => h.$1.toLowerCase() == 'content-type' && h.$2.startsWith('text/event-stream'));

  /// The host whose app turned the certificate down.
  String? _refusedHost(Detail d) {
    if (d.kind != 'event' || !d.error.contains('--passthrough')) return null;
    final host = Uri.tryParse(d.url)?.host ?? '';
    return host.isEmpty ? null : host;
  }

  Widget _actions(BuildContext context, Detail d) {
    final t = AppLocalizations.of(context), p = Palette.of(context), a = RequestActions(context, widget.session);
    Widget action(String tip, IconData icon, VoidCallback run) => IconButton(
      tooltip: tip,
      icon: Icon(icon, size: 15, color: p.faint),
      onPressed: run,
    );
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        action(
          '${t.resend}  ${Command.resend.keys}',
          CupertinoIcons.arrow_clockwise,
          () => unawaited(a.resendAll([d.id])),
        ),
        action(
          '${t.editResend}  ${Command.editResend.keys}',
          CupertinoIcons.square_pencil,
          () => unawaited(compose(context, widget.session, from: d, body: _request)),
        ),
        action(t.mapThis, CupertinoIcons.doc_on_clipboard, () {
          unawaited(
            hasFileDialogs ? a.answerFromCopy(d.id) : a.addRule(Rule(url: withoutQuery(d.url), method: d.method)),
          );
        }),
        CopyButton(
          () => curlOf(d, _request),
          tooltip: '${t.copyCurl}  ${Command.copyCurl.keys}',
          icon: CupertinoIcons.chevron_left_slash_chevron_right,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), d = _detail;
    if (d == null) {
      return ColoredBox(
        color: p.sheet,
        child: Center(child: SelectableText(_error)),
      );
    }
    final socket = d.kind == 'websocket';
    final streams = socket || _isEventStream(d.responseHeader);
    final tab = switch (_tab) {
      _Tab.messages => streams ? _Tab.messages : _Tab.response,
      _Tab.response when streams && _asMessages => _Tab.messages,
      _ => _tab,
    };
    final tabs = [
      if (streams) (_Tab.messages, socket ? t.messages : t.events),
      (_Tab.response, t.response),
      (_Tab.responseHeaders, t.responseHeaders),
      (_Tab.request, t.request),
      (_Tab.requestHeaders, t.requestHeaders),
    ];
    _tabs = [
      if (d.kind != 'event')
        for (final (tab, _) in tabs) tab,
    ];
    final (_, path) = splitUrl(d.url);
    final color = signalColor(p, status: d.status, failed: d.error.isNotEmpty, done: d.done);
    return LayoutBuilder(
      builder: (context, box) {
        // A low window has better use for the space.
        final low = box.maxHeight <= 440;
        return ColoredBox(
          color: p.sheet,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // Leaves room for the content, however much there is to say.
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: max(box.maxHeight * (low ? .3 : .7), 0)),
                child: SingleChildScrollView(
                  child: Container(
                    width: double.infinity,
                    color: p.band,
                    padding: const EdgeInsets.fromLTRB(16, 10, 10, 12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text.rich(
                                TextSpan(
                                  children: [
                                    if (d.status > 0)
                                      TextSpan(
                                        text: '${d.status}  ',
                                        style: TextStyle(color: color),
                                      ),
                                    TextSpan(text: d.method),
                                    if (!d.done)
                                      TextSpan(
                                        text: '  ${t.receiving}',
                                        style: Type.small.copyWith(color: p.accent, fontWeight: FontWeight.w400),
                                      ),
                                  ],
                                ),
                                style: Type.title.merge(Type.figures),
                                maxLines: 1,
                              ),
                            ),
                            if (d.kind == 'http') _actions(context, d),
                            IconButton(
                              tooltip: t.close,
                              icon: Icon(CupertinoIcons.xmark, size: 14, color: p.faint),
                              onPressed: () => widget.session.select(null),
                            ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 2, right: 6),
                          child: SelectableText.rich(
                            TextSpan(
                              children: [
                                TextSpan(
                                  text: d.url.substring(0, d.url.length - path.length),
                                  style: TextStyle(color: p.faint),
                                ),
                                TextSpan(text: path),
                              ],
                            ),
                            maxLines: low ? 2 : 3,
                            minLines: 1,
                          ),
                        ),
                        if (d.sentTo.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, right: 6),
                            child: SelectableText(
                              t.sentTo(d.sentTo),
                              maxLines: 2,
                              minLines: 1,
                              style: Type.small.copyWith(color: p.accent),
                            ),
                          ),
                        if (d.held.isNotEmpty)
                          Align(
                            alignment: Alignment.centerLeft,
                            child: Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: FilledButton(
                                onPressed: () => unawaited(showHeld(context, widget.session)),
                                child: Text(t.reviewHeld),
                              ),
                            ),
                          ),
                        if (d.note.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, right: 6),
                            child: SelectableText(d.note, style: Type.small.copyWith(color: p.warning)),
                          ),
                        if (d.error.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, right: 6),
                            child: SelectableText(
                              d.error,
                              maxLines: 4,
                              minLines: 1,
                              style: Type.small.copyWith(color: p.danger),
                            ),
                          ),
                        if (_refusedHost(d) case final host?)
                          TextButton(
                            onPressed: () => unawaited(RequestActions(context, widget.session).dontDecrypt(host)),
                            child: Text(t.dontDecrypt(host)),
                          ),
                        if (d.rules.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6, right: 6),
                            child: Text(
                              t.changedBy(d.rules.join(', ')),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Type.small.copyWith(color: p.accent),
                            ),
                          ),
                        if (d.kind != 'event' && !low)
                          Padding(
                            padding: const EdgeInsets.only(top: 12),
                            child: Wrap(
                              spacing: 24,
                              runSpacing: 8,
                              children: [
                                if (d.app.isNotEmpty)
                                  Tooltip(
                                    message: d.appPath,
                                    child: _Fact(t.app, d.app, icon: AppIcon(d.appPath, size: 14)),
                                  ),
                                _Fact(t.size, formatSize(d.response.size)),
                                _Fact(t.waited, formatTime(d.firstByte > Duration.zero ? d.firstByte : d.duration)),
                                if (d.firstByte > Duration.zero)
                                  _Fact(t.receivedIn, formatTime(d.duration - d.firstByte)),
                                if (d.proto.isNotEmpty) _Fact(t.protocol, d.proto),
                                if (d.start case final start?) _Fact(t.started, formatClock(start)),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              // A refused connection has neither headers nor content.
              if (d.kind != 'event') ...[
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  decoration: BoxDecoration(
                    color: p.band,
                    border: Border(bottom: BorderSide(color: p.line)),
                  ),
                  child: Align(
                    alignment: Alignment.centerLeft,
                    child: Segments(options: tabs, selected: tab, onSelect: _show),
                  ),
                ),
                Expanded(
                  child: switch (tab) {
                    _Tab.response => BodyView(
                      key: ValueKey(('response', d.id)),
                      info: d.response,
                      data: _response!,
                      header: d.responseHeader,
                      running: !d.done,
                    ),
                    _Tab.request => BodyView(
                      key: ValueKey(('request', d.id)),
                      info: d.request,
                      data: _request!,
                      header: d.requestHeader,
                      running: !d.done,
                    ),
                    _Tab.responseHeaders => _Headers(d.responseHeader),
                    _Tab.requestHeaders => _Headers(d.requestHeader),
                    _Tab.messages => MessagesView(
                      key: ValueKey(d.id),
                      session: widget.session,
                      id: d.id,
                      running: !d.done,
                    ),
                  },
                ),
              ],
            ],
          ),
        );
      },
    );
  }
}

/// A figure under its name.
class _Fact extends StatelessWidget {
  const _Fact(this.name, this.value, {this.icon});
  final String name, value;
  final Widget? icon;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(name, style: Type.caption.copyWith(color: Palette.of(context).faint)),
      const SizedBox(height: 1),
      Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (icon != null) ...[icon!, const SizedBox(width: 5)],
          Flexible(child: Text(value, style: Type.small.merge(Type.figures))),
        ],
      ),
    ],
  );
}

class _Headers extends StatelessWidget {
  const _Headers(this.block);
  final String block;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), rows = parseHeaders(block);
    if (rows.isEmpty) {
      return Center(
        child: Text(t.noHeaders, style: TextStyle(color: p.faint)),
      );
    }
    return Stack(
      children: [
        FieldTable(rows, clear: 28),
        Positioned(top: 5, right: 10, child: CopyButton(() => block.trim())),
      ],
    );
  }
}
