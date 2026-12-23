import 'dart:async';
import 'dart:convert';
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
import 'panel.dart';
import 'segments.dart';

enum _Tab { body, headers, query, messages }

class DetailPane extends StatefulWidget {
  const DetailPane({super.key, required this.session, required this.id});

  final EngineSession session;
  final int id;

  @override
  State<DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<DetailPane> {
  // Kept while moving through the list.
  static _Tab _requestTab = _Tab.body, _responseTab = _Tab.body;

  // Streams remember which of their two views was wanted last.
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

  /// The tabs as they are now, for the keys: first the request, with a place
  /// for each tab it may have, then the response.
  List<(_Tab, bool)?> _tabs = const [];

  bool _key(KeyEvent e) {
    final i = tabOf(e);
    if (i == null || i >= _tabs.length || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    if (_tabs[i] case (final tab, final response)) _show(tab, response: response);
    return true;
  }

  void _show(_Tab tab, {required bool response}) => setState(() {
    if (!response) {
      _requestTab = tab;
      return;
    }
    if (tab != _Tab.headers) _asMessages = tab == _Tab.messages;
    _responseTab = tab == _Tab.messages ? _Tab.body : tab;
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

  Widget _actions(BuildContext context, Detail d, {required bool short}) {
    final t = AppLocalizations.of(context), p = Palette.of(context), a = RequestActions(context, widget.session);
    final prefs = widget.session.prefs;
    Widget action(String label, String tip, IconData icon, VoidCallback run) => Padding(
      padding: const EdgeInsets.only(left: 5),
      child: Tooltip(
        message: tip,
        child: short
            ? IconButton(
                style: IconButton.styleFrom(backgroundColor: p.raised, foregroundColor: p.ink),
                icon: Icon(icon, size: 14),
                onPressed: run,
              )
            : TextButton.icon(
                style: const ButtonStyle(
                  minimumSize: WidgetStatePropertyAll(Size(0, 26)),
                  padding: WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)),
                ),
                icon: Icon(icon, size: 13),
                label: Text(label),
                onPressed: run,
              ),
      ),
    );
    final marked = widget.session.loaded[d.id]?.marked ?? false;
    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        if (d.kind == 'http') ...[
          action(
            t.resendShort,
            '${t.resend}  ${Command.resend.keys}',
            CupertinoIcons.arrow_clockwise,
            () => unawaited(a.resendAll([d.id])),
          ),
          action(
            t.editShort,
            '${t.editResend}  ${Command.editResend.keys}',
            CupertinoIcons.pencil,
            () => unawaited(compose(context, widget.session, from: d, body: _request)),
          ),
          const SizedBox(width: 4),
          CopyButton(
            () => curlOf(d, _request),
            tooltip: '${t.copyCurl}  ${Command.copyCurl.keys}',
            icon: CupertinoIcons.chevron_left_slash_chevron_right,
          ),
        ],
        IconButton(
          tooltip: '${marked ? t.unmark : t.mark}  ${Command.mark.keys}',
          icon: Icon(
            marked ? CupertinoIcons.bookmark_fill : CupertinoIcons.bookmark,
            size: 14,
            color: marked ? p.accent : null,
          ),
          onPressed: () => unawaited(a.mark([d.id], !marked)),
        ),
        if (d.kind != 'event')
          IconButton(
            tooltip: prefs.stacked ? t.sideBySide : t.oneAboveOther,
            icon: Icon(prefs.stacked ? CupertinoIcons.square_split_2x1 : CupertinoIcons.square_split_1x2),
            onPressed: () => setState(() {
              prefs
                ..stacked = !prefs.stacked
                ..save();
            }),
          ),
        IconButton(
          tooltip: t.close,
          icon: const Icon(CupertinoIcons.xmark, size: 13),
          onPressed: () => widget.session.select(null),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), d = _detail;
    if (d == null) return Panel(child: Center(child: SelectableText(_error)));
    // A refused connection has neither headers nor content.
    if (d.kind == 'event') {
      _tabs = const [];
      return Panel(
        child: Align(
          alignment: Alignment.topLeft,
          child: SingleChildScrollView(child: _summary(context, d, low: false)),
        ),
      );
    }
    final (request, response) = _sides(context, d);
    return LayoutBuilder(
      builder: (context, box) {
        // A low window has better use for the space.
        final low = box.maxHeight <= 440, prefs = widget.session.prefs;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // Leaves room for the content, however much there is to say.
            ConstrainedBox(
              constraints: BoxConstraints(maxHeight: max(box.maxHeight * (low ? .3 : .5), 0)),
              child: ClipRRect(
                borderRadius: Sizes.panel,
                child: ColoredBox(
                  color: p.sheet,
                  child: SingleChildScrollView(child: _summary(context, d, low: low)),
                ),
              ),
            ),
            const SizedBox(height: Sizes.gap),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final across = !prefs.stacked && box.maxWidth >= 2 * _least + Sizes.gap;
                  final room = (across ? box.maxWidth : box.maxHeight) - Sizes.gap;
                  final least = across ? _least : min(90.0, max(0.0, room / 2));
                  final first = (room * prefs.request).clamp(least, max(least, room - least)).toDouble();
                  return Flex(
                    direction: across ? Axis.horizontal : Axis.vertical,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(width: across ? first : null, height: across ? null : first, child: request),
                      Gutter(
                        axis: across ? Axis.horizontal : Axis.vertical,
                        onDrag: (by) => setState(() {
                          prefs
                            ..request = ((first + by) / room).clamp(.1, .9)
                            ..save();
                        }),
                      ),
                      Expanded(child: response),
                    ],
                  );
                },
              ),
            ),
          ],
        );
      },
    );
  }

  /// What was asked, how it went, and what can be done with it.
  Widget _summary(BuildContext context, Detail d, {required bool low}) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final (_, path) = splitUrl(d.url);
    final failed = d.error.isNotEmpty;
    Widget line(Widget child) => Padding(padding: const EdgeInsets.only(top: 6, right: 6), child: child);
    return LayoutBuilder(
      builder: (context, box) => Padding(
        padding: const EdgeInsets.fromLTRB(14, 9, 7, 10),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Padding(
                    padding: const EdgeInsets.only(top: 3),
                    child: SelectableText.rich(
                      TextSpan(
                        children: [
                          if (d.status > 0)
                            TextSpan(
                              text: '${d.status} ',
                              style: Type.strong.copyWith(
                                color: signalColor(p, status: d.status, failed: failed),
                              ),
                            ),
                          TextSpan(text: '${d.method} ', style: Type.strong),
                          TextSpan(
                            text: d.url.substring(0, d.url.length - path.length),
                            style: TextStyle(color: p.faint),
                          ),
                          TextSpan(text: path),
                        ],
                      ),
                      style: Type.figures.copyWith(fontSize: Type.title.fontSize),
                      maxLines: low ? 1 : 2,
                      minLines: 1,
                    ),
                  ),
                ),
                const SizedBox(width: 8),
                _actions(context, d, short: box.maxWidth < 620),
              ],
            ),
            if (d.sentTo.isNotEmpty)
              line(
                SelectableText(
                  t.sentTo(d.sentTo),
                  maxLines: 2,
                  minLines: 1,
                  style: Type.small.copyWith(color: p.faint),
                ),
              ),
            if (d.held.isNotEmpty)
              line(
                FilledButton(onPressed: () => unawaited(showHeld(context, widget.session)), child: Text(t.reviewHeld)),
              ),
            if (d.note.isNotEmpty) line(SelectableText(d.note, style: Type.small.copyWith(color: p.warning))),
            if (failed)
              line(SelectableText(d.error, maxLines: 4, minLines: 1, style: Type.small.copyWith(color: p.danger))),
            if (_refusedHost(d) case final host?)
              line(
                TextButton(
                  onPressed: () => unawaited(RequestActions(context, widget.session).dontDecrypt(host)),
                  child: Text(t.dontDecrypt(host)),
                ),
              ),
            if (d.rules.isNotEmpty)
              line(
                Text(
                  t.changedBy(d.rules.join(', ')),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Type.small.copyWith(color: p.faint),
                ),
              ),
            if (d.kind != 'event' && !low)
              line(
                Wrap(
                  spacing: 16,
                  runSpacing: 4,
                  children: [
                    if (d.app.isNotEmpty)
                      Tooltip(
                        message: d.appPath,
                        child: _Fact('', d.app, icon: AppIcon(d.appPath, size: 14)),
                      ),
                    if (d.proto.isNotEmpty) _Fact('', d.proto),
                    _Fact(t.size, formatSize(d.response.size)),
                    _Fact(t.waited, formatTime(d.firstByte > Duration.zero ? d.firstByte : d.duration)),
                    if (!d.done)
                      Text(t.receiving, style: Type.small.copyWith(color: p.accent))
                    else if (d.firstByte > Duration.zero)
                      _Fact(t.receivedIn, formatTime(d.duration - d.firstByte)),
                    if (d.start case final start?) _Fact(t.started, formatClock(start)),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// The panel with the request, and the one with the response.
  (Widget, Widget) _sides(BuildContext context, Detail d) {
    final t = AppLocalizations.of(context);
    final socket = d.kind == 'websocket', streams = socket || _isEventStream(d.responseHeader);
    final at = splitUrl(d.url).$2, from = at.indexOf('?');
    final query = from < 0
        ? const <FormPart>[]
        : parseForm('application/x-www-form-urlencoded', utf8.encode(at.substring(from + 1).split('#').first)) ??
              const [];
    final asked = parseHeaders(d.requestHeader), answered = parseHeaders(d.responseHeader);
    final empty = d.request.size == 0 && _request!.bytes.isEmpty && _request!.problem.isEmpty;
    final requestTabs = [
      if (!empty) (_Tab.body, t.bodyTab),
      (_Tab.headers, '${t.requestPart} ${asked.length}'),
      if (query.isNotEmpty) (_Tab.query, '${t.query} ${query.length}'),
    ];
    final responseTabs = [
      if (streams) (_Tab.messages, socket ? t.messages : t.events),
      (_Tab.body, t.bodyTab),
      (_Tab.headers, '${t.responsePart} ${answered.length}'),
    ];
    _tabs = [
      for (final tab in [_Tab.body, _Tab.headers, _Tab.query])
        requestTabs.any((r) => r.$1 == tab) ? (tab, false) : null,
      for (final (tab, _) in responseTabs) (tab, true),
    ];
    final requestTab = requestTabs.any((r) => r.$1 == _requestTab) ? _requestTab : requestTabs.first.$1;
    final responseTab = streams && _responseTab == _Tab.body && _asMessages ? _Tab.messages : _responseTab;

    Widget side({required bool response}) {
      Widget head(List<Widget> tools) => PanelHead(
        title: response ? t.response : t.request,
        start: Segments(
          options: response ? responseTabs : requestTabs,
          selected: response ? responseTab : requestTab,
          onSelect: (tab) => _show(tab, response: response),
        ),
        tools: tools,
      );
      final header = response ? d.responseHeader : d.requestHeader;
      return switch (response ? responseTab : requestTab) {
        _Tab.body => Panel(
          child: BodyView(
            key: ValueKey((response, d.id)),
            info: response ? d.response : d.request,
            data: response ? _response! : _request!,
            header: header,
            running: !d.done,
            head: head,
          ),
        ),
        _Tab.headers => Panel(
          head: head([CopyButton(() => header.trim())]),
          child: (response ? answered : asked).isEmpty
              ? Center(
                  child: Text(t.noHeaders, style: TextStyle(color: Palette.of(context).faint)),
                )
              : FieldTable(response ? answered : asked),
        ),
        _Tab.query => Panel(
          head: head([CopyButton(() => at.substring(from + 1))]),
          child: FieldTable([for (final q in query) (q.name, q.value)]),
        ),
        _Tab.messages => Panel(
          head: head(const []),
          child: MessagesView(key: ValueKey(d.id), session: widget.session, id: d.id, running: !d.done),
        ),
      };
    }

    return (side(response: false), side(response: true));
  }
}

/// The least width of the request and of the response beside each other.
const _least = 290.0;

/// A figure after its name.
class _Fact extends StatelessWidget {
  const _Fact(this.name, this.value, {this.icon});
  final String name, value;
  final Widget? icon;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (icon != null) ...[icon!, const SizedBox(width: 6)],
      if (name.isNotEmpty) ...[
        Text(name, style: Type.small.copyWith(color: Palette.of(context).faint)),
        const SizedBox(width: 4),
      ],
      Flexible(
        child: Text(value, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.small.merge(Type.figures)),
      ),
    ],
  );
}
