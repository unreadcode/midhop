import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'body_view.dart';
import 'copy_button.dart';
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
            : await client.body(id, response: false, limit: _limit);
        final response = before?.response.stored == d.response.stored && _response != null
            ? _response
            : await client.body(id, response: true, limit: _limit);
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
    final (_, path) = splitUrl(d.url);
    final color = signalColor(p, status: d.status, failed: d.error.isNotEmpty, done: d.done);
    return ColoredBox(
      color: p.sheet,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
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
                    maxLines: 3,
                    minLines: 1,
                  ),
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
                if (d.kind != 'event')
                  Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Wrap(
                      spacing: 24,
                      runSpacing: 8,
                      children: [
                        if (d.app.isNotEmpty) Tooltip(message: d.appPath, child: _Fact(t.app, d.app)),
                        _Fact(t.size, formatSize(d.response.size)),
                        _Fact(t.waited, formatTime(d.firstByte > Duration.zero ? d.firstByte : d.duration)),
                        if (d.firstByte > Duration.zero) _Fact(t.receivedIn, formatTime(d.duration - d.firstByte)),
                        if (d.proto.isNotEmpty) _Fact(t.protocol, d.proto),
                      ],
                    ),
                  ),
              ],
            ),
          ),
          // A refused connection has neither headers nor content.
          if (d.kind != 'event') ...[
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
                _Tab.messages => _Messages(d.frames),
              },
            ),
          ],
        ],
      ),
    );
  }
}

/// A figure under its name.
class _Fact extends StatelessWidget {
  const _Fact(this.name, this.value);
  final String name, value;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(name, style: Type.caption.copyWith(color: Palette.of(context).faint)),
      const SizedBox(height: 1),
      Text(value, style: Type.small.merge(Type.figures)),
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
        SelectionArea(
          child: ListView.builder(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 12),
            itemCount: rows.length,
            itemBuilder: (context, i) {
              final (name, value) = rows[i];
              return Padding(
                // Keeps the first line clear of the copy button.
                padding: EdgeInsets.only(bottom: 6, right: i == 0 ? 28 : 0),
                child: name.isEmpty
                    ? Text(value, style: Type.mono.copyWith(color: p.faint))
                    : Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          SizedBox(
                            width: 150,
                            child: Text(name, style: Type.mono.copyWith(color: p.codeName)),
                          ),
                          const SizedBox(width: 12),
                          Expanded(child: Text(value, style: Type.mono)),
                        ],
                      ),
              );
            },
          ),
        ),
        Positioned(top: 5, right: 10, child: CopyButton(() => block.trim())),
      ],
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
