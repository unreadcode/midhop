import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'compose.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// Shows the messages that wait at a breakpoint, one after the other, until
/// none is left.
Future<void> showHeld(BuildContext context, EngineSession session) => showSheet<void>(
  context,
  kind: 'held',
  dismissible: false,
  builder: (_) => _Breakpoint(session: session),
);

class _Breakpoint extends StatefulWidget {
  const _Breakpoint({required this.session});

  final EngineSession session;

  @override
  State<_Breakpoint> createState() => _BreakpointState();
}

class _BreakpointState extends State<_Breakpoint> {
  final _method = TextEditingController(), _url = TextEditingController(), _status = TextEditingController();
  final _headers = TextEditingController(), _body = TextEditingController();
  Held? _held;
  String _originalBody = '';
  bool _loaded = false, _asText = false, _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_follow);
    _next();
  }

  @override
  void dispose() {
    widget.session.removeListener(_follow);
    for (final c in [_method, _url, _status, _headers, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  /// Keeps what is being edited as long as it waits.
  void _follow() {
    if (!mounted || _busy) return;
    if (!widget.session.held.any((h) => h.id == _held?.id)) return _next();
    setState(() {}); // the number of others
  }

  void _next() {
    final next = widget.session.held.firstOrNull;
    if (next == null) {
      // It may still be opening.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && widget.session.held.isEmpty) closeSheet(context);
      });
      return;
    }
    _held = next;
    _method.text = next.method;
    _url.text = next.url;
    _status.text = '${next.status}';
    _headers.text = next.header.replaceAll('\r\n', '\n').trimRight();
    _body.text = _originalBody = _error = '';
    _loaded = false;
    if (mounted) setState(() {});
    unawaited(_loadBody(next));
  }

  Future<void> _loadBody(Held h) async {
    String? text;
    try {
      final bytes = h.size == 0 ? Uint8List(0) : await widget.session.connected.heldBody(h.id);
      text = editableBody(BodyInfo(size: h.size, stored: h.size), BodyData(bytes, ''));
    } on EngineError {
      return; // released meanwhile, which the session will tell
    } on IOException {
      return;
    }
    if (!mounted || _held != h) return;
    setState(() {
      _loaded = true;
      _asText = text != null;
      _body.text = _originalBody = text ?? '';
    });
  }

  Future<void> _release({bool abort = false, bool edit = false}) async {
    final h = _held, gone = AppLocalizations.of(context).goneNow;
    if (h == null || _busy || edit && !_loaded) return;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await widget.session.release(
        h.id,
        abort: abort,
        edit: edit
            ? {
                'method': _method.text,
                'url': _url.text,
                'status': int.tryParse(_status.text.trim()) ?? 0,
                'header': _headers.text,
                if (_asText && _body.text != _originalBody) 'body': _body.text,
              }
            : null,
      );
      _held = null;
    } on EngineError catch (e) {
      if (e.code != 404) _error = e.message; // otherwise it is gone already
    } on IOException {
      _error = gone;
    }
    if (!mounted) return;
    setState(() => _busy = false);
    if (_error.isEmpty) _next();
  }

  bool get _changed {
    final h = _held;
    return h != null &&
        (_method.text != h.method && !h.response ||
            _url.text != h.url && !h.response ||
            _status.text != '${h.status}' && h.response ||
            _headers.text != h.header.replaceAll('\r\n', '\n').trimRight() ||
            _body.text != _originalBody);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), h = _held;
    void go() => unawaited(_release(edit: _changed));
    void typed(String _) => setState(() {});
    final others = widget.session.held.length - 1;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): go,
        const SingleActivator(LogicalKeyboardKey.enter, control: true): go,
      },
      child: Sheet(
        title: h?.response ?? false ? t.heldResponse : t.heldRequest,
        width: 820,
        height: 640,
        error: _error,
        leading: others > 0
            ? TextButton(
                onPressed: _busy ? null : () => unawaited(widget.session.releaseAll()),
                child: Text(t.releaseAll(others + 1)),
              )
            : null,
        actions: [
          TextButton(
            style: TextButton.styleFrom(foregroundColor: p.danger),
            onPressed: _busy ? null : () => unawaited(_release(abort: true)),
            child: Text(t.abort),
          ),
          FilledButton(onPressed: _busy ? null : go, child: Text(_changed ? t.releaseChanged : t.release)),
        ],
        child: h == null
            ? const SizedBox()
            : Padding(
                padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (h.response)
                      Row(
                        children: [
                          SizedBox(
                            width: 96,
                            child: Field(controller: _status, hint: t.statusCode, mono: true, onChanged: typed),
                          ),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Text(
                              '${h.method} ${h.url}',
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: Type.small.copyWith(color: p.faint),
                            ),
                          ),
                        ],
                      )
                    else
                      Row(
                        children: [
                          SizedBox(
                            width: 96,
                            child: Field(controller: _method, hint: t.method, mono: true, onChanged: typed),
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Field(controller: _url, hint: 'https://', mono: true, onChanged: typed),
                          ),
                        ],
                      ),
                    const SizedBox(height: 12),
                    Expanded(
                      flex: 2,
                      child: Field(label: t.headers, controller: _headers, mono: true, fill: true, onChanged: typed),
                    ),
                    // Another status may allow content.
                    if (!h.bodyless || h.response && h.method != 'HEAD') ...[
                      const SizedBox(height: 12),
                      Expanded(
                        flex: 3,
                        child: _loaded && !_asText
                            ? Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(t.body, style: Type.small.copyWith(color: p.faint)),
                                  const SizedBox(height: 8),
                                  Text(t.bodyKept(formatSize(h.size))),
                                ],
                              )
                            : Field(label: t.body, controller: _body, mono: true, fill: true, onChanged: typed),
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}
