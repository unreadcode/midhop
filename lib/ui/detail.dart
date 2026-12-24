import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/code.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'body_view.dart';
import 'breakpoint.dart';
import 'commands.dart';
import 'compose.dart';
import 'copy_button.dart';
import 'drafts.dart';
import 'messages.dart';
import 'method_tag.dart';
import 'overview.dart';
import 'palette.dart';
import 'panel.dart';
import 'segments.dart';
import 'settings.dart';
import 'take_value.dart';
import 'window.dart';
import 'windows.dart';

enum _Tab { overview, raw, headers, query, body, messages }

class DetailPane extends StatefulWidget {
  const DetailPane({super.key, required this.session, required this.id, this.onAnswer, this.tools, this.onClose});

  final EngineSession session;
  final int id;

  /// For the messages of a WebSocket that belongs to a request on screen.
  final MessageTools? tools;

  /// Hears of every change. With this, only the answer is shown, as the request
  /// is on screen already.
  final ValueChanged<Detail>? onAnswer;

  /// Closes it where it is not that of the list.
  final VoidCallback? onClose;

  @override
  State<DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<DetailPane> {
  // Kept while moving through the list.
  static _Tab _requestTab = _Tab.overview, _responseTab = _Tab.body;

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
    if (i == null || i >= _tabs.length || !hasKeyboard(context)) return false;
    if (_tabs[i] case (final tab, final response)) _show(tab, response: response);
    return true;
  }

  void _show(_Tab tab, {required bool response}) => setState(() {
    if (!response) {
      _requestTab = tab;
      return;
    }
    if (tab == _Tab.body || tab == _Tab.messages) _asMessages = tab == _Tab.messages;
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
        widget.onAnswer?.call(d);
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

  /// The host that asked for a client certificate, got none, and turned the
  /// request down, as far as one can tell. Many ask but do not insist.
  String? _askingHost(Detail d) {
    final tls = d.link?.tls;
    if (tls == null || !tls.asked || tls.sent.isNotEmpty) return null;
    if (d.error.isEmpty && !const {400, 401, 403, 495, 496}.contains(d.status)) return null;
    final host = Uri.tryParse(d.sentTo.isEmpty ? d.url : d.sentTo)?.host ?? '';
    return host.isEmpty ? null : host;
  }

  /// The header and the content as one text. Built again only if one of them
  /// has changed, as the view reads it anew.
  final _raws = <bool, (Detail, BodyData, BodyData)>{};

  BodyData _raw(AppLocalizations t, Detail d, {required bool response}) {
    final body = response ? _response! : _request!;
    if (_raws[response] case (
      final Detail of,
      final BodyData from,
      final BodyData raw,
    ) when identical(of, d) && identical(from, body)) {
      return raw;
    }
    final header = (response ? d.responseHeader : d.requestHeader).replaceAll('\r\n', '\n').trimRight();
    final binary = body.encoding.isNotEmpty || looksBinary(body.bytes);
    final size = formatSize((response ? d.response : d.request).size);
    final bytes = BytesBuilder(copy: false)
      ..add(utf8.encode(header))
      ..add(utf8.encode(header.isEmpty || body.bytes.isEmpty ? '' : '\n\n'))
      ..add(binary ? utf8.encode('<${t.binaryBody(size)}>') : body.bytes);
    final raw = BodyData(bytes.takeBytes(), '', problem: body.problem);
    _raws[response] = (d, body, raw);
    return raw;
  }

  List<Widget> _actions(BuildContext context, Detail d) {
    final t = AppLocalizations.of(context), a = RequestActions(context, widget.session);
    final prefs = widget.session.prefs, marked = widget.session.loaded[d.id]?.marked ?? false;
    MenuItemButton item(String name, VoidCallback run, [Command? key]) => MenuItemButton(
      onPressed: run,
      trailingIcon: key == null ? null : Text(key.keys, style: Type.small.copyWith(color: Palette.of(context).faint)),
      child: Text(name),
    );
    return [
      if (d.kind == 'http' || d.kind == 'websocket') ...[
        IconButton(
          tooltip: '${d.kind == 'http' ? t.resend : t.connectAgain}  ${Command.resend.keys}',
          icon: const Icon(CupertinoIcons.arrow_clockwise, size: 14),
          onPressed: () => unawaited(a.resendAll([d.id])),
        ),
        IconButton(
          tooltip: '${d.kind == 'http' ? t.editResend : t.editConnect}  ${Command.editResend.keys}',
          icon: const Icon(CupertinoIcons.pencil, size: 14),
          onPressed: () => compose(widget.session, from: d, body: _request),
        ),
      ],
      MenuAnchor(
        consumeOutsideTap: true,
        alignmentOffset: const Offset(0, 4),
        menuChildren: [
          if (d.kind == 'http')
            item(
              t.copyCurl,
              () => unawaited(Clipboard.setData(ClipboardData(text: curlOf(d, _request)))),
              Command.copyCurl,
            ),
          if (d.kind == 'http')
            SubmenuButton(
              menuChildren: [for (final l in Language.values) item(l.title, () => unawaited(a.copyCode(d.id, l)))],
              child: Text(t.copyCode),
            ),
          item(marked ? t.unmark : t.mark, () => unawaited(a.mark([d.id], !marked)), Command.mark),
          if (d.kind != 'event')
            item(
              prefs.beside ? t.oneAboveOther : t.sideBySide,
              () => setState(() {
                prefs
                  ..beside = !prefs.beside
                  ..save();
              }),
            ),
        ],
        builder: (_, menu, _) => IconButton(
          tooltip: t.more,
          icon: const Icon(CupertinoIcons.ellipsis, size: 14),
          onPressed: () => menu.isOpen ? menu.close() : menu.open(),
        ),
      ),
      IconButton(
        tooltip: t.close,
        icon: const Icon(CupertinoIcons.xmark, size: 13),
        onPressed: widget.onClose ?? widget.session.closeDetail,
      ),
    ];
  }

  @override
  Widget build(BuildContext context) {
    final d = _detail;
    if (d == null) return Panel(child: Center(child: SelectableText(_error)));
    final (request, response) = _sides(context, d);
    if (widget.onAnswer != null) return response ?? request;
    // A refused connection has neither headers nor content.
    if (response == null) return request;
    final prefs = widget.session.prefs;
    return LayoutBuilder(
      builder: (context, box) {
        final across = prefs.beside && box.maxWidth >= 2 * _least + Sizes.gap;
        final room = (across ? box.maxWidth : box.maxHeight) - Sizes.gap;
        final least = across ? _least : min(150.0, max(0.0, room / 2));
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
    );
  }

  /// The address, and what the user has to know or to decide.
  Widget _address(BuildContext context, Detail d, {required bool low}) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final path = splitUrl(d.url).$2, query = path.indexOf('?'), scheme = d.url.indexOf('://');
    final host = scheme < 0 ? 0 : scheme + 3;
    Widget line(Widget child) => Padding(padding: const EdgeInsets.only(top: 5, right: 7), child: child);
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 3, 5, 3),
      decoration: BoxDecoration(
        border: Border(bottom: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: SelectableText.rich(
                  TextSpan(
                    children: [
                      for (final (text, color) in [
                        (d.url.substring(0, host), p.codeText),
                        (d.url.substring(host, d.url.length - path.length), p.methods['DELETE']!.$2),
                        (query < 0 ? path : path.substring(0, query), p.methods['GET']!.$2),
                        (query < 0 ? '' : path.substring(query), p.codeValue),
                      ])
                        TextSpan(
                          text: text,
                          style: TextStyle(color: color),
                        ),
                    ],
                  ),
                  maxLines: low ? 1 : 2,
                  minLines: 1,
                ),
              ),
              CopyButton(() => d.url, tooltip: '${t.copyUrl}  ${Command.copyUrl.keys}'),
            ],
          ),
          if (d.held.isNotEmpty)
            line(
              FilledButton(onPressed: () => unawaited(showHeld(context, widget.session)), child: Text(t.reviewHeld)),
            ),
          if (d.note.isNotEmpty) line(SelectableText(d.note, style: Type.small.copyWith(color: p.warning))),
          if (d.log.isNotEmpty)
            line(
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(t.scriptLog, style: Type.small.copyWith(color: p.faint)),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SelectableText(d.log.trimRight(), maxLines: low ? 1 : 4, minLines: 1, style: Type.mono),
                  ),
                ],
              ),
            ),
          if (d.error.isNotEmpty)
            line(SelectableText(d.error, maxLines: 4, minLines: 1, style: Type.small.copyWith(color: p.danger))),
          if (_refusedHost(d) case final host?)
            line(
              TextButton(
                onPressed: () => unawaited(RequestActions(context, widget.session).dontDecrypt(host)),
                child: Text(t.dontDecrypt(host)),
              ),
            ),
          if (_askingHost(d) case final host?) ...[
            line(Text(t.clientCertAsked(host), style: Type.small.copyWith(color: p.warning))),
            line(
              TextButton(
                onPressed: () => unawaited(showSettings(context, widget.session, clientCertFor: host)),
                child: Text(t.addClientCert),
              ),
            ),
          ],
        ],
      ),
    );
  }

  /// The panel with the request, and the one with the response if there can
  /// be one.
  (Widget, Widget?) _sides(BuildContext context, Detail d) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final event = d.kind == 'event', socket = d.kind == 'websocket', only = widget.onAnswer != null;
    final streams = socket || _isEventStream(d.responseHeader);
    final at = splitUrl(d.url).$2, from = at.indexOf('?');
    final query = from < 0
        ? const <FormPart>[]
        : parseForm('application/x-www-form-urlencoded', utf8.encode(at.substring(from + 1).split('#').first)) ??
              const [];
    // The first line of HTTP/1.1 is no field. The raw text has it.
    List<(String, String)> fields(String header) => [
      for (final field in parseHeaders(header))
        if (field.$1.isNotEmpty) field,
    ];
    final asked = fields(d.requestHeader), answered = fields(d.responseHeader);
    final empty = d.request.size == 0 && _request!.bytes.isEmpty && _request!.problem.isEmpty;
    final requestTabs = [
      (_Tab.overview, t.overview),
      if (!event) ...[
        (_Tab.raw, t.raw),
        (_Tab.headers, t.requestHeaders),
        if (query.isNotEmpty) (_Tab.query, t.query),
        if (!empty) (_Tab.body, t.fieldRequestBody),
      ],
    ];
    final responseTabs = [
      (_Tab.raw, t.raw),
      (_Tab.headers, t.responseHeaders),
      (_Tab.body, t.fieldResponseBody),
      if (streams) (_Tab.messages, socket ? t.messages : t.events),
      if (only) (_Tab.overview, t.overview),
    ];
    _tabs = [
      if (!only)
        for (final tab in [_Tab.overview, _Tab.raw, _Tab.headers, _Tab.query, _Tab.body])
          requestTabs.any((r) => r.$1 == tab) ? (tab, false) : null,
      if (!event)
        for (final (tab, _) in responseTabs) (tab, true),
    ];
    final requestTab = requestTabs.any((r) => r.$1 == _requestTab) ? _requestTab : _Tab.overview;
    final wanted = _responseTab == _Tab.overview && !only ? _Tab.body : _responseTab;
    final responseTab = streams && wanted == _Tab.body && _asMessages ? _Tab.messages : wanted;

    Widget content({required bool response}) {
      final header = response ? d.responseHeader : d.requestHeader;
      final info = response ? d.response : d.request;
      VoidCallback? save({required bool raw}) => !hasFileDialogs
          ? null
          : () => unawaited(RequestActions(context, widget.session).saveBody(d.id, response: response, raw: raw));
      return switch (response ? responseTab : requestTab) {
        _Tab.overview => Overview(d),
        _Tab.raw => BodyView(
          key: ValueKey((response, d.id, 'raw')),
          info: info,
          data: _raw(t, d, response: response),
          header: header,
          running: !d.done,
          wrap: widget.session.prefs.wrap,
          raw: true,
          wire: () => wireBytes(header, (response ? _response! : _request!).bytes),
          onSave: save(raw: true),
        ),
        _Tab.body => BodyView(
          key: ValueKey((response, d.id)),
          info: info,
          data: response ? _response! : _request!,
          header: header,
          running: !d.done,
          wrap: widget.session.prefs.wrap,
          onSave: save(raw: false),
          protos: widget.session.protos,
          url: d.url,
          response: response,
          onProtos: () => unawaited(showSettings(context, widget.session, at: SettingsPart.protos)),
          onKeep: !response
              ? null
              : (path, value) => unawaited(keepValue(context, widget.session, id: d.id, path: path, value: value)),
        ),
        _Tab.headers =>
          (response ? answered : asked).isEmpty
              ? Center(
                  child: Text(t.noHeaders, style: TextStyle(color: p.faint)),
                )
              : FieldTable(response ? answered : asked, copy: () => header.trim()),
        _Tab.query => FieldTable([for (final q in query) (q.name, q.value)], copy: () => at.substring(from + 1)),
        _Tab.messages => MessagesView(
          key: ValueKey(d.id),
          session: widget.session,
          id: d.id,
          running: !d.done,
          writable: d.writable,
          tools: widget.tools,
        ),
      };
    }

    Widget head({required bool response, required List<Widget> tools}) => PanelHead(
      start: Segments(
        options: response ? responseTabs : requestTabs,
        selected: response ? responseTab : requestTab,
        counts: {_Tab.headers: (response ? answered : asked).length, if (!response) _Tab.query: query.length},
        onSelect: (tab) => _show(tab, response: response),
      ),
      tools: tools,
    );

    return (
      Panel(
        head: head(
          response: false,
          tools: [
            if (d.method.isNotEmpty) ...[const SizedBox(width: 6), MethodTag(d.method), const SizedBox(width: 4)],
            ..._actions(context, d),
          ],
        ),
        child: LayoutBuilder(
          builder: (context, box) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              // Leaves room for the content, however much there is to say.
              ConstrainedBox(
                constraints: BoxConstraints(maxHeight: max(box.maxHeight * .5, 0)),
                child: SingleChildScrollView(child: _address(context, d, low: box.maxHeight < 160)),
              ),
              Expanded(child: content(response: false)),
            ],
          ),
        ),
      ),
      event
          ? null
          : Panel(
              head: head(
                response: true,
                tools: [
                  if (d.proto.isNotEmpty) FactTag(d.proto, color: p.success),
                  if (d.grpc case (final code, _) when code > 0 && d.status < 400)
                    FactTag('gRPC $code', color: p.danger)
                  else if (d.fault case final fault? when d.status < 400)
                    FactTag('${fault.kind} ${d.status}', color: fault.partial ? p.warning : p.danger)
                  else if (d.status > 0)
                    FactTag(
                      '${d.status}',
                      color: signalColor(p, status: d.status, failed: d.error.isNotEmpty),
                    ),
                  if (only) ...[
                    FactTag(d.done ? formatTime(d.duration) : t.receiving),
                    FactTag(formatSize(d.response.size)),
                    const SizedBox(width: 4),
                    IconButton(
                      tooltip: t.showInList,
                      icon: const Icon(CupertinoIcons.list_bullet, size: 14),
                      onPressed: () {
                        Drafts.of(widget.session).hide();
                        widget.session.select(d.id, open: true);
                      },
                    ),
                  ],
                  const SizedBox(width: 5),
                ],
              ),
              child: only && d.error.isNotEmpty
                  ? Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                          child: SelectableText(
                            d.error,
                            maxLines: 3,
                            minLines: 1,
                            style: Type.small.copyWith(color: p.danger),
                          ),
                        ),
                        Expanded(child: content(response: true)),
                      ],
                    )
                  : content(response: true),
            ),
    );
  }
}

/// The least width of the request and of the response beside each other.
const _least = 290.0;
