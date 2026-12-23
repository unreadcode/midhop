import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/curl.dart';
import '../engine/environments.dart';
import '../engine/format.dart';
import '../engine/http_file.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../engine/take.dart';
import '../l10n/app_localizations.dart';
import 'environments.dart';
import 'favorites.dart';
import 'palette.dart';
import 'sheet.dart';
import 'take_value.dart';
import 'windows.dart';

/// Opens an empty request, or one to change and send again: [from] is captured,
/// [saved] is in the file [source]. Returns whether it was sent.
Future<bool> compose(
  BuildContext context,
  EngineSession session, {
  Detail? from,
  BodyData? body,
  HttpSource? source,
  Saved? saved,
}) async =>
    await showSheet<bool>(
      context,
      dismissible: false, // what was typed would be gone
      builder: (_) => _Compose(session: session, from: from, body: body, source: source, saved: saved),
    ) ??
    false;

/// The captured request [d] as one to keep, or null if its body is not text or
/// not all there.
Saved? savedOf(Detail d, BodyData? body) {
  final text = editableBody(d.request, body);
  return text == null
      ? null
      : Saved(
          method: d.method,
          url: d.url,
          headers: Draft(headers: fieldsToSend(d, parseHeaders(d.requestHeader))).headerText,
          body: text,
          http1: d.proto.startsWith('HTTP/1'),
        );
}

/// Sends a captured request again as it was, and returns the new record.
Future<int?> resend(EngineSession session, Detail d) async => session.client?.replay(
  method: d.method,
  url: d.url,
  headers: Draft(headers: fieldsToSend(d, parseHeaders(d.requestHeader))).headerText,
  bodyFrom: d.request.size > 0 ? d.id : 0,
  http1: d.proto.startsWith('HTTP/1'),
);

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
  const _Compose({required this.session, this.from, this.body, this.source, this.saved});

  final EngineSession session;
  final Detail? from;
  final BodyData? body;
  final HttpSource? source;
  final Saved? saved;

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

  /// Where the request is kept, and as what.
  late HttpSource? _source = widget.source;
  late Saved? _saved = widget.saved;
  Environments? _environments;

  /// What becomes a variable when the answer is there.
  late final _takes = [for (final take in widget.saved?.takes ?? const <Take>[]) TakeFields(take, _typed)];
  final _removed = <TakeFields>[]; // still shown until the next frame

  @override
  void initState() {
    super.initState();
    for (final c in [_method, _url, _headers, _body]) {
      c.addListener(_typed);
    }
    Environments.saved.addListener(_readEnvironments);
    widget.session.prefs.environment.addListener(_readEnvironments);
    _readEnvironments();
    if (widget.saved case final r?) {
      _method.text = r.method;
      _url.text = r.url;
      _headers.text = r.headers;
      _body.text = r.body;
    }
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
    Environments.saved.removeListener(_readEnvironments);
    widget.session.prefs.environment.removeListener(_readEnvironments);
    for (final c in [_method, _url, _headers, _body]) {
      c.dispose();
    }
    for (final take in [..._takes, ..._removed]) {
      take.dispose();
    }
    super.dispose();
  }

  /// For the button that saves, and the address with its values.
  void _typed() {
    if (mounted && _source != null) setState(() {});
  }

  void _readEnvironments() {
    _environments = _source == null ? null : Environments.near(_source!.path);
    _typed();
  }

  /// Which environment is in use, and what the address is with it.
  Widget _environment(AppLocalizations t, Palette p, HttpSource source, Environments all) {
    final missing = <String>{};
    final url = source.file.fill(
      _url.text.trim(),
      missing,
      chosen: all.values(widget.session.prefs.environment.value),
      shared: all.values(Environments.shared),
      show: true,
    );
    final (text, colour) = all.bad.isNotEmpty
        ? (t.environmentsBad(all.bad), p.warning)
        : missing.isNotEmpty
        ? (t.favoriteMissing(missing.join(', ')), p.warning)
        : (url == _url.text.trim() ? '' : url, p.faint);
    return Padding(
      padding: const EdgeInsets.only(top: 6),
      child: Row(
        children: [
          Expanded(
            child: Tooltip(
              message: text,
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.small.copyWith(color: colour),
              ),
            ),
          ),
          const SizedBox(width: 10),
          EnvironmentChoice(session: widget.session, names: all.names),
          EditEnvironments(session: widget.session, path: source.path),
        ],
      ),
    );
  }

  bool get _http1 => _saved?.http1 ?? widget.from?.proto.startsWith('HTTP/1') ?? false;

  Saved get _now => Saved(
    name: _saved?.name ?? '',
    method: _method.text.trim().toUpperCase(),
    url: _url.text.trim(),
    headers: _headers.text.trim(),
    body: _body.text,
    http1: _http1,
    takes: [
      for (final take in _takes)
        if (!take.blank) take.value,
    ],
  );

  /// Tells which of the values to take cannot be, if there is one.
  bool _badTake(AppLocalizations t, List<Take> takes) {
    final bad = takes.where((take) => !take.valid).firstOrNull;
    if (bad == null) return false;
    setState(() => _error = Environments.isVariable(bad.name) ? t.badTake(bad.path) : t.badVariable(bad.name));
    return true;
  }

  Widget _takeRow(AppLocalizations t, TakeFields take) => Padding(
    key: ObjectKey(take),
    padding: const EdgeInsets.only(bottom: 6),
    child: Row(
      children: [
        SizedBox(
          width: 180,
          child: Field(controller: take.name, hint: 'token', mono: true),
        ),
        const Padding(padding: EdgeInsets.symmetric(horizontal: 8), child: Text('=')),
        Expanded(
          child: Field(controller: take.path, hint: 'data.token', mono: true),
        ),
        const SizedBox(width: 4),
        IconButton(
          tooltip: t.removeTake,
          icon: const Icon(CupertinoIcons.minus, size: 13),
          onPressed: () => setState(() {
            _takes.remove(take);
            _removed.add(take);
          }),
        ),
      ],
    ),
  );

  /// Keeps the request, or the changes to the one that is kept.
  Future<void> _keep() async {
    final t = AppLocalizations.of(context), now = _now;
    if (_keepBody) return setState(() => _error = t.notText);
    if (_badTake(t, now.takes)) return;
    setState(() => _error = '');
    try {
      final HttpSource? source;
      if (_source case final file?) {
        await file.change(old: _saved, to: now);
        source = await HttpSource.load(file.path);
      } else {
        source = await keepFavorite(context, widget.session, now);
      }
      if (source == null || !mounted) return;
      setState(() {
        _source = source;
        // As it reads now, or the next change would not find it.
        _saved = source!.file.requests.lastWhere(
          (r) =>
              r.method == now.method &&
              r.url == now.url &&
              r.body.trim() == now.body.trim() &&
              (now.name.isEmpty || r.name == now.name),
          orElse: () => now,
        );
      });
      _readEnvironments();
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    }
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
    final d = widget.from, t = AppLocalizations.of(context);
    if (_sending) return;
    final now = _now;
    if (_source != null && _badTake(t, now.takes)) return;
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
    var headers = _headers.text, body = _body.text, url = _url.text.trim();
    if (!keep) {
      headers = const LineSplitter()
          .convert(headers)
          .where((l) => !l.toLowerCase().startsWith('content-encoding:'))
          .join('\n');
    }
    try {
      if (_source case final file?) {
        final ready = await file.ready(
          Saved(url: url, headers: headers, body: body),
          widget.session.prefs.environment.value,
        );
        (url, headers, body) = (ready.url, ready.headers, ready.body);
      }
      final id = await widget.session.connected.replay(
        method: _method.text.trim().toUpperCase(),
        url: url,
        headers: headers,
        body: keep ? '' : body,
        bodyFrom: keep ? d.id : 0,
        http1: _http1,
      );
      if (_source case final source?) {
        followUp(t, widget.session, id, source, saved: _saved!.same(now) ? _saved : null, takes: now.takes);
      }
      if (!mounted) return;
      widget.session.select(id, open: true); // the answer is what one waits for
      if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context, true);
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e) ?? (e is IOException ? t.goneNow : null);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem); // what was typed stays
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
        title: _saved != null && _saved!.name.isNotEmpty
            ? _saved!.name
            : d == null
            ? t.compose
            : t.editResend,
        width: 820,
        height: 600,
        error: _error,
        leading: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextButton(onPressed: () => unawaited(_paste()), child: Text(t.pasteCurl)),
            const SizedBox(width: 4),
            TextButton(
              onPressed: _source != null && _saved!.same(_now) ? null : () => unawaited(_keep()),
              child: Text(_source == null ? t.addFavorite : t.save),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
          FilledButton(onPressed: _sending ? null : () => unawaited(_send()), child: Text(t.send)),
        ],
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 14, 20, 16),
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
              if ((_source, _environments) case (final source?, final all?)) _environment(t, p, source, all),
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
              if (_source != null) ...[
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: Tooltip(
                        message: t.takesHelp,
                        child: Text(
                          _takes.isEmpty ? '' : t.takes,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.small.copyWith(color: p.faint),
                        ),
                      ),
                    ),
                    TextButton(
                      onPressed: () => setState(() => _takes.add(TakeFields(const Take('', ''), _typed))),
                      child: Text(t.addTake),
                    ),
                  ],
                ),
                if (_takes.isNotEmpty)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 100),
                    child: SingleChildScrollView(
                      padding: const EdgeInsets.only(top: 6),
                      child: Column(children: [for (final take in _takes) _takeRow(t, take)]),
                    ),
                  ),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
