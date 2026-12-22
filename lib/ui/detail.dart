import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'body_view.dart';
import 'palette.dart';
import 'segments.dart';
import 'track.dart';

enum _Tab { response, responseHeaders, request, requestHeaders, messages }

class DetailPane extends StatefulWidget {
  const DetailPane({super.key, required this.session, required this.id});

  final EngineSession session;
  final int id;

  @override
  State<DetailPane> createState() => _DetailPaneState();
}

class _DetailPaneState extends State<DetailPane> {
  static const _limit = 1000000;

  // Kept while moving through the list.
  static _Tab _tab = _Tab.response;

  Detail? _detail;
  BodyData? _request, _response;
  String _error = '';
  bool _loading = false, _again = false;
  int _tick = -1;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(DetailPane old) {
    super.didUpdateWidget(old);
    if (_tick != widget.session.tick && !(_detail?.done ?? false)) unawaited(_load());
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
        final before = _detail;
        final d = await client.record(widget.id);
        final request = before?.request.stored == d.request.stored && _request != null
            ? _request
            : await client.body(widget.id, response: false, limit: _limit);
        final response = before?.response.stored == d.response.stored && _response != null
            ? _response
            : await client.body(widget.id, response: true, limit: _limit);
        if (!mounted) return;
        setState(() {
          _detail = d;
          _request = request;
          _response = response;
          _error = '';
        });
      } on EngineError catch (e) {
        if (mounted) setState(() => _error = e.message);
      } on IOException {
        // The session reports a lost engine.
      }
    } while (_again && mounted);
    _loading = false;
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
    final tab = _tab == _Tab.messages && d.kind != 'websocket' ? _Tab.response : _tab;
    final (host, path) = splitUrl(d.url);
    final color = signalColor(p, status: d.status, failed: d.error.isNotEmpty, done: d.done);
    return ColoredBox(
      color: p.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 8, 10),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const SizedBox(height: 5),
                      Text(path.isEmpty ? host : path, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.title),
                      const SizedBox(height: 3),
                      Text.rich(
                        TextSpan(
                          children: [
                            TextSpan(text: d.method),
                            if (d.status > 0) ...[
                              const TextSpan(text: ' · '),
                              TextSpan(
                                text: '${d.status}',
                                style: TextStyle(color: color, fontWeight: FontWeight.w600),
                              ),
                            ],
                            if (d.proto.isNotEmpty) TextSpan(text: ' · ${d.proto}'),
                            TextSpan(text: ' · ${formatSize(d.response.size)}'),
                            if (!d.done)
                              TextSpan(
                                text: ' · ${t.receiving}',
                                style: TextStyle(color: p.accent),
                              ),
                          ],
                        ),
                        style: Type.small.copyWith(color: p.faint),
                      ),
                      const SizedBox(height: 3),
                      SelectableText(d.url, maxLines: 3, minLines: 1, style: Type.small),
                      if (d.error.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: SelectableText(d.error, maxLines: 4, minLines: 1, style: TextStyle(color: p.danger)),
                        ),
                    ],
                  ),
                ),
                IconButton(
                  tooltip: t.close,
                  icon: const Icon(Icons.close, size: 18),
                  onPressed: () => widget.session.select(null),
                ),
              ],
            ),
          ),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
            decoration: BoxDecoration(
              border: Border(bottom: BorderSide(color: p.line)),
            ),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [
                  (_Tab.response, t.response),
                  (_Tab.responseHeaders, t.responseHeaders),
                  (_Tab.request, t.request),
                  (_Tab.requestHeaders, t.requestHeaders),
                  if (d.kind == 'websocket') (_Tab.messages, t.messages),
                ],
                selected: tab,
                onSelect: (value) => setState(() => _tab = value),
              ),
            ),
          ),
          Expanded(
            child: switch (tab) {
              _Tab.response => BodyView(
                key: const ValueKey('response'),
                info: d.response,
                data: _response!,
                header: d.responseHeader,
                running: !d.done,
              ),
              _Tab.request => BodyView(
                key: const ValueKey('request'),
                info: d.request,
                data: _request!,
                header: d.requestHeader,
                running: !d.done,
              ),
              _Tab.responseHeaders => _Headers(d.responseHeader),
              _Tab.requestHeaders => _Headers(d.requestHeader),
              _Tab.messages => _Messages(d.frames),
            },
          ),
        ],
      ),
    );
  }
}

class _Headers extends StatelessWidget {
  const _Headers(this.block);
  final String block;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), rows = parseHeaders(block);
    if (rows.isEmpty) {
      return Center(
        child: Text(AppLocalizations.of(context).noHeaders, style: TextStyle(color: p.faint)),
      );
    }
    return SelectionArea(
      child: ListView.builder(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
        itemCount: rows.length,
        itemBuilder: (context, i) {
          final (name, value) = rows[i];
          return Padding(
            padding: const EdgeInsets.only(bottom: 3),
            child: Text.rich(
              TextSpan(
                children: [
                  if (name.isNotEmpty)
                    TextSpan(
                      text: '$name: ',
                      style: TextStyle(color: p.accent),
                    ),
                  TextSpan(text: value),
                ],
              ),
              style: Type.mono,
            ),
          );
        },
      ),
    );
  }
}

class _Messages extends StatelessWidget {
  const _Messages(this.frames);
  final List<Frame> frames;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    return ListView.builder(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      itemExtent: 24,
      itemCount: frames.length,
      itemBuilder: (context, i) {
        final f = frames[i];
        return Row(
          children: [
            SizedBox(
              width: 90,
              child: Text(formatTime(f.at), style: TextStyle(color: p.faint)),
            ),
            SizedBox(
              width: 80,
              child: Text(
                f.fromClient ? t.sent : t.received,
                style: TextStyle(color: f.fromClient ? p.accent : p.success),
              ),
            ),
            SizedBox(width: 100, child: Text(f.kind)),
            Text(formatSize(f.length)),
          ],
        );
      },
    );
  }
}
