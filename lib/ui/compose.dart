import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/curl.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'sheet.dart';

/// Opens an empty request, or a captured one to change and send again.
Future<void> compose(BuildContext context, EngineSession session, {Detail? from, BodyData? body}) => showDialog<void>(
  context: context,
  barrierDismissible: false, // what was typed would be gone
  builder: (_) => _Compose(session: session, from: from, body: body),
);

/// Sends a captured request again as it was, and selects the new record.
Future<void> resend(EngineSession session, Detail d) async {
  final id = await session.client?.replay(
    method: d.method,
    url: d.url,
    headers: Draft(headers: fieldsToSend(d, parseHeaders(d.requestHeader))).headerText,
    bodyFrom: d.request.size > 0 ? d.id : 0,
    http1: d.proto.startsWith('HTTP/1'),
  );
  if (id != null) session.select(id);
}

/// The text of a body, or null if it is not text or not all there.
String? editableBody(BodyInfo info, BodyData? data) {
  if (info.size == 0) return '';
  if (data == null ||
      data.problem.isNotEmpty ||
      info.truncated.isNotEmpty ||
      data.encoding.isNotEmpty ||
      data.bytes.length >= editLimit) {
    return null;
  }
  try {
    return looksBinary(data.bytes) ? null : utf8.decode(data.bytes);
  } on FormatException {
    return null;
  }
}

class _Compose extends StatefulWidget {
  const _Compose({required this.session, this.from, this.body});

  final EngineSession session;
  final Detail? from;
  final BodyData? body;

  @override
  State<_Compose> createState() => _ComposeState();
}

class _ComposeState extends State<_Compose> {
  final _method = TextEditingController(text: 'GET'), _url = TextEditingController();
  final _headers = TextEditingController(), _body = TextEditingController();
  String _original = '';
  bool _keepBody = false; // cannot be shown as text
  bool _sending = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    final d = widget.from;
    if (d == null) return;
    _method.text = d.method;
    _url.text = d.url;
    _headers.text = Draft(headers: fieldsToSend(d, parseHeaders(d.requestHeader))).headerText;
    final text = editableBody(d.request, widget.body);
    _original = _body.text = text ?? '';
    _keepBody = text == null && d.request.truncated.isEmpty;
  }

  @override
  void dispose() {
    for (final c in [_method, _url, _headers, _body]) {
      c.dispose();
    }
    super.dispose();
  }

  Future<void> _paste() async {
    final t = AppLocalizations.of(context);
    final text = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted) return;
    if (!text.trimLeft().startsWith('curl')) {
      setState(() => _error = t.notCurl);
      return;
    }
    _fill(text);
  }

  /// A command typed or pasted as the address. The field has taken out its line
  /// breaks, which mean something after a backslash.
  Future<void> _fromField(String typed) async {
    final clip = (await Clipboard.getData(Clipboard.kTextPlain))?.text ?? '';
    if (!mounted) return;
    String flat(String s) => s.replaceAll(RegExp(r'\s'), '');
    _fill(flat(clip) == flat(typed) ? clip : typed);
  }

  void _fill(String command) {
    final t = AppLocalizations.of(context);
    try {
      final d = parseCurl(command);
      setState(() {
        _method.text = d.method;
        _url.text = d.url;
        _headers.text = d.headerText;
        _body.text = d.body;
        _keepBody = false;
        _original = '';
        _error = '';
      });
    } on CurlError catch (e) {
      setState(() => _error = t.curlPart(e.what));
    }
  }

  Future<void> _send() async {
    final d = widget.from, gone = AppLocalizations.of(context).stoppedTitle;
    if (_sending) return;
    setState(() {
      _sending = true;
      _error = '';
    });
    // An untouched body goes out byte for byte, compressed if it was.
    final keep =
        d != null &&
        d.request.size > 0 &&
        d.request.truncated.isEmpty &&
        (_keepBody || _body.text == _original) &&
        (_keepBody || _original.isNotEmpty);
    var headers = _headers.text;
    if (!keep) {
      headers = const LineSplitter()
          .convert(headers)
          .where((l) => !l.toLowerCase().startsWith('content-encoding:'))
          .join('\n');
    }
    try {
      final id = await widget.session.connected.replay(
        method: _method.text.trim().toUpperCase(),
        url: _url.text.trim(),
        headers: headers,
        body: keep ? '' : _body.text,
        bodyFrom: keep ? d.id : 0,
        http1: d?.proto.startsWith('HTTP/1') ?? false,
      );
      if (!mounted) return;
      widget.session.select(id);
      closeSheet(context);
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IOException {
      if (mounted) setState(() => _error = gone); // what was typed stays
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), d = widget.from;
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): () => unawaited(_send()),
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () => unawaited(_send()),
      },
      child: Sheet(
        title: d == null ? t.compose : t.editResend,
        width: 820,
        height: 600,
        error: _error,
        leading: TextButton(onPressed: () => unawaited(_paste()), child: Text(t.pasteCurl)),
        actions: [
          TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
          FilledButton(onPressed: _sending ? null : () => unawaited(_send()), child: Text(t.send)),
        ],
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 4, 20, 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  SizedBox(
                    width: 96,
                    child: Field(controller: _method, hint: t.method, mono: true),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Field(
                      controller: _url,
                      hint: 'https://',
                      mono: true,
                      autofocus: true,
                      // A whole command pasted here is taken apart.
                      onChanged: (v) {
                        if (RegExp(r'^\s*curl\s').hasMatch(v)) unawaited(_fromField(v));
                      },
                      onSubmitted: (_) => unawaited(_send()),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Expanded(
                child: Field(
                  label: t.headers,
                  controller: _headers,
                  hint: 'Accept: application/json',
                  mono: true,
                  fill: true,
                ),
              ),
              const SizedBox(height: 12),
              Expanded(
                child: _keepBody
                    ? Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(t.body, style: Type.small.copyWith(color: p.faint)),
                          const SizedBox(height: 8),
                          Text(t.bodyKept(formatSize(d!.request.size))),
                          const SizedBox(height: 4),
                          TextButton(onPressed: () => setState(() => _keepBody = false), child: Text(t.bodyReplace)),
                        ],
                      )
                    : Field(
                        label: t.body,
                        controller: _body,
                        hint: d != null && d.request.truncated.isNotEmpty ? t.bodyCut : '',
                        mono: true,
                        fill: true,
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
