import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/check.dart';
import '../engine/client.dart';
import '../engine/cookies.dart';
import '../engine/curl.dart';
import '../engine/environments.dart';
import '../engine/format.dart';
import '../engine/graphql.dart';
import '../engine/graphql_request.dart';
import '../engine/http_file.dart';
import '../engine/kept_messages.dart';
import '../engine/models.dart';
import '../engine/request_parts.dart';
import '../engine/session.dart';
import '../engine/take.dart';
import '../engine/upload.dart';
import '../engine/written.dart';
import '../l10n/app_localizations.dart';
import 'checks.dart';
import 'choice.dart';
import 'commands.dart';
import 'detail.dart';
import 'drafts.dart';
import 'favorites.dart';
import 'kept_messages.dart';
import 'messages.dart';
import 'pair_table.dart';
import 'palette.dart';
import 'panel.dart';
import 'segments.dart';
import 'sheet.dart';
import 'take_value.dart';
import 'window.dart';

/// Opens a request to change and send again: [from] is captured, [saved] is in
/// the file [source]. It takes the place of the captured requests in the main
/// window.
void compose(EngineSession session, {Detail? from, BodyData? body, HttpSource? source, Saved? saved}) =>
    Drafts.of(session).open(RequestDraft(from: from, body: body, source: source, saved: saved));

/// The captured request [d] as one to keep, or null if its body is not text or
/// not all there.
Saved? savedOf(Detail d, BodyData? body) {
  if (isSocket(d)) return Saved(method: socketMethod, url: urlToSend(d), headers: headersToSend(d));
  final text = editableBody(d.request, body);
  if (text == null) return null;
  final headers = headersToSend(d);
  return Saved(
    method: d.method,
    url: d.url,
    headers: text.isEmpty ? headers : withoutEncoding(headers),
    body: text,
    http1: d.proto.startsWith('HTTP/1'),
  );
}

/// Sends a captured request again as it was, and returns the new record.
Future<int?> resend(EngineSession session, Detail d) async {
  final socket = isSocket(d);
  final id = await session.client?.replay(
    method: d.method,
    url: urlToSend(d),
    headers: headersToSend(d),
    bodyFrom: d.request.size > 0 && !socket ? d.id : 0,
    http1: d.proto.startsWith('HTTP/1'),
  );
  if (socket && id != null) session.reopened[id] = d.id;
  return id;
}

/// How the JetBrains editors write a WebSocket into a .http file.
const socketMethod = 'WEBSOCKET';

const requestMethods = ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'HEAD', 'OPTIONS'];

/// What [Written.kind] is for a GraphQL request.
final graphqlBody = _BodyKind.graphql.name;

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

enum _Part { query, auth, headers, body, takes, checks, messages }

enum _BodyKind {
  none(''),
  json('application/json'),
  graphql('application/json'),
  form('application/x-www-form-urlencoded'),
  multipart('multipart/form-data'),
  text('text/plain'),
  file('application/octet-stream');

  const _BodyKind(this.type);

  /// The content type that belongs to it.
  final String type;

  /// Those that share their text.
  int get _group => switch (this) {
    multipart => 1,
    file => 2,
    graphql => 3,
    _ => 0,
  };
}

/// Where a request is written, with its answer below.
class ComposePage extends StatefulWidget {
  const ComposePage({super.key, required this.session, required this.draft});

  final EngineSession session;
  final RequestDraft draft;

  @override
  State<ComposePage> createState() => _ComposePageState();
}

class _ComposePageState extends State<ComposePage> {
  final _method = TextEditingController(text: 'GET'), _url = TextEditingController();
  final _body = TextEditingController(), _file = TextEditingController();
  final _urlFocus = FocusNode();

  /// Those of a GraphQL query, which is in [_body].
  final _variables = TextEditingController();

  /// The JSON that a query was read from, with its kind and content type, and
  /// what the query was then.
  ({String json, String query, String variables, _BodyKind kind, String type})? _fromJson;

  // The address and the headers count. Their tables are another way to edit
  // them, and also hold what is turned off.
  final _headers = TextEditingController();
  String _lastUrl = '', _lastHeaders = '', _lastBody = '';
  List<Pair> _queryPairs = [], _headerPairs = [], _formPairs = [];
  bool _asText = false;

  final _token = TextEditingController(), _user = TextEditingController(), _password = TextEditingController();
  AuthKind _auth = AuthKind.none;

  _BodyKind _bodyKind = _BodyKind.none;
  String _original = '';
  bool _keepBody = false; // cannot be shown as text
  bool _bodyLost = false; // nor was it there after a restart
  bool _literal = false; // from elsewhere, so that it must not name files

  /// What was written for the other kinds of body.
  final _others = <int, (String, List<Pair>)>{};
  int _group = 0; // that the text belongs to, even while none is sent

  _Part _part = _Part.query;
  double _share = .45; // of the height, for the request
  bool _sending = false, _saying = false;
  bool _withCookies = true; // as long as the tab is open
  String _error = '';

  /// The record of what was sent last, and what is known of it.
  int? _sent;
  Detail? _answer;

  HttpSource? get _source => widget.draft.source;
  Saved? get _saved => widget.draft.saved;

  /// The file whose variables and environments count: a new request can use
  /// those of its group before it is kept.
  HttpSource? _home;
  HttpSource? _seen;
  String? _groupSeen;
  List<Take> _takesSeen = const [];
  Environments? _environments;

  /// What becomes a variable when the answer is there.
  late final _takes = [
    for (final take in widget.draft.written?.takes ?? widget.draft.saved?.takes ?? const <Take>[])
      TakeFields(take, _typed),
  ];
  final _removed = <TakeFields>[]; // still shown until the next frame

  /// What the answer has to be like.
  late final _checks = CheckRows(widget.draft.written?.checks ?? widget.draft.saved?.checks ?? const [], _typed);

  /// What is sent over a WebSocket again and again. This is its body in the file.
  late final _messages = MessageRows(_typed);

  /// The address decides once it tells. Before that, and where a variable stands
  /// for its server, it is what was chosen, or what the address said last.
  bool get _socket => isSocketUrl(_url.text) || _asSocket && !_web.hasMatch(_url.text);
  static final _web = RegExp(r'^\s*https?://', caseSensitive: false);
  bool _asSocket = false;

  bool get _graphql => !_socket && _bodyKind == _BodyKind.graphql;

  bool get _connected => _answer?.id == _sent && (_answer?.writable ?? false);

  /// Whether what was sent last is a WebSocket that has not ended, open or not.
  bool get _open => _connected || _sentSocket && (_answer?.id != _sent || !_answer!.done);
  bool _sentSocket = false;

  /// Gives up a WebSocket whose server is still to be reached.
  Completer<void>? _opening;

  /// The engine that has it. Another one knows nothing of it.
  EngineClient? _sentBy;

  void _sessionChanged() {
    if (_sentBy == null || widget.session.client == _sentBy) return;
    setState(() {
      // It may use the number of a record that had not ended for another one.
      if (_answer?.id != _sent || !_answer!.done) _sent = _answer = null;
      _sentBy = null;
      _sentSocket = false;
    });
  }

  /// The message that is being written.
  final _message = TextEditingController();

  /// What messages said before their variables got values, which are not for a
  /// file.
  final _asTyped = <String, String>{};

  @override
  void initState() {
    super.initState();
    _seen = _source;
    _groupSeen = widget.draft.group;
    _takesSeen = _saved?.takes ?? const [];
    _literal = widget.draft.written?.literal ?? widget.draft.captured;
    if (widget.draft.written case final w?) {
      _goOn(w);
    } else if (widget.draft.saved case final r?) {
      _load(r.method, r.url, r.headers, r.body);
    } else if (widget.draft.from case final d?) {
      final socket = isSocket(d), text = socket ? '' : editableBody(d.request, widget.draft.body);
      _load(d.method, urlToSend(d), headersToSend(d), text ?? '');
      _original = _body.text;
      _keepBody = text == null && d.request.truncated.isEmpty;
    }
    if (_bodyKind != _BodyKind.none || _keepBody || _bodyLost) _part = _Part.body;
    if (_socket && _messages.rows.isNotEmpty) _part = _Part.messages;
    _url.addListener(_urlTyped);
    _headers.addListener(_headersTyped);
    _body.addListener(_bodyTyped);
    _file.addListener(_fileTyped);
    _method.addListener(_typed);
    _variables.addListener(_typed);
    for (final c in [_token, _user, _password]) {
      c.addListener(_authTyped);
    }
    Cookies.of(widget.session).addListener(_typed);
    Environments.saved.addListener(_readEnvironments);
    widget.session.prefs.environment.addListener(_readEnvironments);
    widget.draft.addListener(_keptElsewhere);
    widget.session.addListener(_sessionChanged);
    libraryOf(widget.session).addListener(_readEnvironments);
    _home = _findHome();
    _environments = _home == null ? null : Environments.near(_home!.path);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _urlFocus.requestFocus();
    });
  }

  @override
  void dispose() {
    _urlFocus.dispose();
    widget.draft.removeListener(_keptElsewhere);
    widget.session.removeListener(_sessionChanged);
    libraryOf(widget.session).removeListener(_readEnvironments);
    Cookies.of(widget.session).removeListener(_typed);
    Environments.saved.removeListener(_readEnvironments);
    widget.session.prefs.environment.removeListener(_readEnvironments);
    for (final c in [_method, _url, _headers, _body, _file, _token, _user, _password, _message, _variables]) {
      c.dispose();
    }
    for (final take in [..._takes, ..._removed]) {
      take.dispose();
    }
    _checks.dispose();
    _messages.dispose();
    if (_open) unawaited(_disconnect(_sent!));
    if (_opening case final opening? when !opening.isCompleted) opening.complete();
    super.dispose();
  }

  /// Fills in what was typed before.
  void _goOn(Written w) {
    _queryPairs = w.query;
    _headerPairs = w.fields;
    _load(w.method, w.url, w.headers, w.body, messages: w.messages);
    if (w.socket) _asSocket = true;
    _bodyKind = _BodyKind.values.asNameMap()[w.kind] ?? _bodyKind;
    _variables.text = w.variables;
    if (_bodyKind != _BodyKind.none) {
      _group = _bodyKind._group;
    } else if (w.graphql) {
      _group = _BodyKind.graphql._group;
    } else if (w.body.startsWith('--') && multipartPairs(w.body) != null) {
      _group = _BodyKind.multipart._group;
    } else if (fileOfBody(w.body) != null) {
      _group = _BodyKind.file._group;
    }
    if (_group != _BodyKind.file._group) _file.clear(); // it was taken for one
    _formPairs = w.form;
    _readBody();
    final d = widget.draft.from;
    if (d != null && !isSocket(d)) {
      _original = editableBody(d.request, widget.draft.body) ?? '';
      _keepBody = w.bodyKept;
    } else {
      _bodyLost = w.bodyKept;
    }
  }

  static List<Pair> _withOff(List<Pair> pairs) => pairs.any((e) => !e.on) ? pairs : const [];

  Written get _written => Written(
    name: widget.draft.name,
    method: _method.text,
    url: _url.text,
    headers: _headers.text,
    body: _body.text,
    variables: _group == _BodyKind.graphql._group ? _variables.text : '',
    graphql: _group == _BodyKind.graphql._group,
    kind: _bodyKind.name,
    socket: _asSocket,
    messages: _messages.typed,
    http1: _http1,
    takes: _now.takes,
    checks: _now.checks,
    query: _withOff(_queryPairs),
    fields: _withOff(_headerPairs),
    form: _withOff(_formPairs),
    captured: widget.draft.captured,
    bodyKept: _keepBody || _bodyLost && _body.text.isEmpty,
    literal: _literal,
  );

  /// The body of a WebSocket has its messages, unless these [messages] are what
  /// was typed.
  void _load(String method, String url, String headers, String body, {List<KeptMessage>? messages}) {
    _asSocket = method == socketMethod || isSocketUrl(url);
    _url.text = url;
    final graph = method == graphqlMethod && !_socket;
    _method.text = switch (method) {
      socketMethod => 'GET',
      graphqlMethod => 'POST',
      _ => method,
    };
    _headers.text = headers;
    final kept = widget.draft.saved;
    if (messages != null) {
      _messages.load(kept != null && _isSocket(kept) ? kept.body : '', messages);
    } else {
      _messages.load(_socket ? body : '');
      if (_socket) body = '';
    }
    final (query, variables) = graph ? splitGraphQL(body) : (body, '');
    body = query;
    _variables.text = variables;
    _fromJson = null;
    _body.text = body;
    _readUrl();
    _readHeaders();
    final type = headerOf(_headerPairs, 'Content-Type').toLowerCase();
    final files = !_literal || filesIn(headers, body).isEmpty;
    _bodyKind = graph
        ? _BodyKind.graphql
        : body.isEmpty
        ? _BodyKind.none
        : files && type.startsWith(_BodyKind.multipart.type) && multipartPairs(body) != null
        ? _BodyKind.multipart
        : files && !isMultipart(type) && fileOfBody(body) != null && !_literal
        ? _BodyKind.file
        : type.startsWith(_BodyKind.form.type)
        ? _BodyKind.form
        : type.contains('json')
        ? _BodyKind.json
        : _BodyKind.text;
    _formPairs = [];
    _group = _bodyKind._group;
    _readBody();
  }

  static bool _isSocket(Saved r) => r.method == socketMethod || isSocketUrl(r.url);

  void _readUrl() {
    _lastUrl = _url.text;
    if (isSocketUrl(_lastUrl)) _asSocket = true;
    if (_web.hasMatch(_lastUrl)) _asSocket = false;
    _queryPairs = keepOff(_queryPairs, pairsOf(queryOf(_lastUrl)));
  }

  void _readHeaders() {
    _lastHeaders = _headers.text;
    _headerPairs = keepOff(_headerPairs, headerPairs(_lastHeaders));
    _readAuth();
  }

  void _readAuth() {
    final (kind, a, b) = authOf(headerOf(_headerPairs, 'Authorization'));
    _auth = kind;
    void put(TextEditingController c, String text) {
      if (c.text != text) c.text = text;
    }

    if (kind == AuthKind.bearer) put(_token, a);
    if (kind == AuthKind.basic) {
      put(_user, a);
      put(_password, b);
    }
  }

  void _readBody() {
    _lastBody = _body.text;
    switch (_bodyKind) {
      case _BodyKind.form:
        _formPairs = keepOff(_formPairs, pairsOf(_lastBody));
      case _BodyKind.multipart:
        if (multipartPairs(_lastBody) case final now?) _formPairs = keepOff(_formPairs, now);
      case _BodyKind.file:
        final path = fileOfBody(_lastBody) ?? '';
        if (_file.text.trim() != path) _file.text = path;
      case _:
    }
  }

  // Listeners also hear of the cursor.

  void _typed() {
    if (mounted) setState(() {});
  }

  void _urlTyped() {
    if (_url.text != _lastUrl) setState(_readUrl);
  }

  void _headersTyped() {
    if (_headers.text != _lastHeaders) setState(_readHeaders);
  }

  void _bodyTyped() {
    if (_body.text != _lastBody) setState(_readBody);
  }

  void _fileTyped() {
    final body = bodyOfFile(_file.text), before = fileOfBody(_body.text) ?? '';
    if (_bodyKind != _BodyKind.file || body == _body.text) return;
    // The type goes with the file, unless somebody chose one.
    final type = headerOf(_headerPairs, 'Content-Type');
    if (type.isEmpty || type == _BodyKind.file.type || type == typeOfFile(before)) {
      _setHeaders(setHeader(_headerPairs, 'Content-Type', typeOfFile(_file.text.trim())));
    }
    setState(() => _body.text = _lastBody = body);
  }

  void _authTyped() {
    final now = switch (_auth) {
      AuthKind.bearer => 'Bearer ${_token.text.trim()}',
      AuthKind.basic => basicAuth(_user.text, _password.text),
      _ => null,
    };
    // Reading a header sets these fields, too.
    if (now == null || authOf(now) == authOf(headerOf(_headerPairs, 'Authorization'))) return;
    _setHeaders(setHeader(_headerPairs, 'Authorization', now), auth: false);
  }

  void _setHeaders(List<Pair> pairs, {bool auth = true}) => setState(() {
    _headerPairs = pairs;
    _headers.text = _lastHeaders = headerLines(pairs);
    if (auth) _readAuth();
  });

  void _setQuery(List<Pair> pairs) => setState(() {
    _queryPairs = pairs;
    _url.text = _lastUrl = withQuery(_url.text, encodePairs(pairs));
  });

  void _setForm(List<Pair> pairs) => setState(() {
    _formPairs = pairs;
    _body.text = _lastBody = encodePairs(pairs);
  });

  void _setMultipart(List<Pair> pairs, [String boundary = '']) => setState(() {
    _formPairs = pairs;
    final first = _lastBody.split('\n').first.trim();
    if (boundary.isEmpty && first.length > 2 && first.startsWith('--')) boundary = first.substring(2);
    if (boundary.isEmpty) boundary = boundaryOf(headerOf(_headerPairs, 'Content-Type'));
    if (boundary.isEmpty) boundary = newBoundary();
    _body.text = _lastBody = multipartText(pairs, boundary);
  });

  void _setAuth(AuthKind kind) {
    _auth = kind;
    _setHeaders(
      setHeader(_headerPairs, 'Authorization', switch (kind) {
        AuthKind.bearer => 'Bearer ${_token.text.trim()}',
        AuthKind.basic => basicAuth(_user.text, _password.text),
        _ => null,
      }),
      auth: false,
    );
  }

  /// The content type goes along, unless it is one that somebody chose.
  void _setBodyKind(_BodyKind kind) {
    if (kind == _bodyKind) return;
    final before = _bodyKind, type = headerOf(_headerPairs, 'Content-Type'), boundary = newBoundary();
    final chosen =
        type.isNotEmpty &&
        type != before.type &&
        !isMultipart(type) &&
        !(before == _BodyKind.file && type == typeOfFile(_file.text.trim()));
    String? untouched;
    setState(() {
      _error = '';
      _bodyKind = kind;
      if (kind == _BodyKind.none) {
        _keepBody = false;
      } else if (kind._group != _group) {
        _others[_group] = (_body.text, _formPairs);
        var (text, pairs) = _others[kind._group] ?? ('', const <Pair>[]);
        final old = _fromJson;
        // A query is JSON in the end, and can be read from it. What was typed
        // in one of them last counts.
        if (kind == _BodyKind.graphql && _group == _BodyKind.json._group) {
          final t = AppLocalizations.of(context), json = _body.text;
          if (old != null && old.json == json) {
            _fromJson = (json: json, query: old.query, variables: old.variables, kind: before, type: type);
          } else if (graphqlFromJson(json) case final read?) {
            _fromJson = (json: json, query: read.query, variables: read.variables, kind: before, type: type);
            text = read.query;
            _variables.text = read.variables;
            if (read.left.isNotEmpty) _error = t.notTaken(read.left.join(', '));
          } else {
            _fromJson = null;
            if (before == _BodyKind.json && json.trim().isNotEmpty && indentWithNames(json) == null) _error = t.notJson;
          }
        } else if (_group == _BodyKind.graphql._group) {
          final asJson = kind == _BodyKind.json || kind == _BodyKind.text, query = _body.text;
          if (old != null && old.query == query && old.variables == _variables.text) {
            if (asJson) text = old.json;
            if (old.kind == kind) untouched = old.type;
          } else if (query.trim().isNotEmpty &&
              (old != null || asJson && (_others[_BodyKind.json._group]?.$1.trim() ?? '').isEmpty)) {
            // What was no query stays as it was, and so does the query.
            final json = graphqlAsJson(query, _variables.text);
            _others[_BodyKind.json._group] = (json, const []);
            _fromJson = (
              json: json,
              query: query,
              variables: _variables.text,
              kind: _BodyKind.json,
              type: _BodyKind.json.type,
            );
            if (kind._group == _BodyKind.json._group) text = json;
            if (asJson) _method.text = 'POST'; // as it was sent until now
          }
        }
        _formPairs = pairs;
        _body.text = _lastBody = text;
        // The rows come along, as far as the other kind can have them.
        if (text.isEmpty && {before, kind}.containsAll(const [_BodyKind.form, _BodyKind.multipart])) {
          _formPairs = [
            for (final p in _others[_group]!.$2)
              if (!p.file) Pair(p.name, p.value, on: p.on),
          ];
          if (kind == _BodyKind.form) _body.text = _lastBody = encodePairs(_formPairs);
        }
        _group = kind._group;
      }
      if (_body.text.isNotEmpty) _readBody();
    });
    if (kind == _BodyKind.multipart) _setMultipart(_formPairs, boundary);
    // Several parts cannot be read as anything else.
    if (chosen && kind != _BodyKind.multipart) return;
    _setHeaders(
      setHeader(_headerPairs, 'Content-Type', switch (kind) {
        _ when untouched != null => untouched!.isEmpty ? null : untouched,
        _BodyKind.none => null,
        // It is known, and stays only where it is right.
        _BodyKind.graphql => type == kind.type ? type : null,
        _BodyKind.multipart => '${kind.type}; boundary=$boundary',
        _BodyKind.file => typeOfFile(_file.text.trim()),
        _ => kind.type,
      }),
    );
  }

  HttpSource? _findHome() =>
      _source ??
      (!widget.draft.captured ? libraryOf(widget.session).at(widget.draft.group ?? widget.session.favorites) : null);

  void _readEnvironments() {
    _home = _findHome();
    _environments = _home == null ? null : Environments.near(_home!.path);
    _typed();
  }

  late String _name = widget.draft.name;

  /// The draft also tells of its title, which changes nothing here.
  void _keptElsewhere() {
    if (_name != widget.draft.name) {
      _name = widget.draft.name;
      _typed();
    }
    if (_source == _seen && widget.draft.group == _groupSeen) return;
    _seen = _source;
    _groupSeen = widget.draft.group;
    if (_saved case final now?) {
      final page = [for (final row in _takes) row.value], after = takesAfter(page, _takesSeen, now.takes);
      for (final row in [..._takes]) {
        if (after.contains(row.value)) continue;
        _takes.remove(row);
        _removed.add(row);
      }
      for (final take in after) {
        if (!page.contains(take)) _takes.add(TakeFields(take, _typed));
      }
      _takesSeen = now.takes;
    }
    _readEnvironments();
  }

  /// What the address is with the environment in use, or what is wrong.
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
    if (text.isEmpty) return const SizedBox();
    return Padding(
      padding: const EdgeInsets.fromLTRB(14, 6, 12, 0),
      child: Tooltip(
        message: text,
        child: Text(
          text,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.small.copyWith(color: colour),
        ),
      ),
    );
  }

  /// Those that go along. A captured request is sent as it was, until it is kept.
  Cookies? get _cookies => widget.draft.captured && _source == null ? null : Cookies.of(widget.session);

  /// What will be added to the headers, and a way to leave it out.
  Widget _cookieLine(AppLocalizations t, Palette p) {
    final environment = widget.session.prefs.environment.value;
    var url = _url.text;
    if ((_home, _environments) case (final source?, final all?)) {
      url = source.file.fill(url, {}, chosen: all.values(environment), shared: all.values(Environments.shared));
    }
    final text = Cookies.has(_headerPairs) ? '' : _cookies?.header(url, environment) ?? '';
    if (text.isEmpty) return const SizedBox();
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
      child: Row(
        children: [
          SizedBox(
            width: 26,
            height: Sizes.control,
            child: Tooltip(
              message: t.sendThis,
              child: Checkbox(value: _withCookies, onChanged: (on) => setState(() => _withCookies = on!)),
            ),
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Opacity(
              opacity: _withCookies ? 1 : .5,
              child: Text(
                'Cookie: $text',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: Type.mono.copyWith(color: p.faint),
              ),
            ),
          ),
        ],
      ),
    );
  }

  bool get _http1 =>
      _saved?.http1 ?? widget.draft.from?.proto.startsWith('HTTP/1') ?? widget.draft.written?.http1 ?? false;

  /// As it was read, as long as it says the same.
  String get _graphqlText {
    final now = joinGraphQL(_body.text, _variables.text), old = _saved;
    if (old == null || old.method != graphqlMethod) return now;
    final (query, variables) = splitGraphQL(old.body);
    return joinGraphQL(query, variables) == now ? old.body : now;
  }

  Saved get _now {
    final method = _method.text.trim().toUpperCase();
    return Saved(
      name: widget.draft.name,
      method: _graphql
          ? graphqlMethod
          : !_socket
          ? (method.isEmpty ? 'GET' : method)
          // Which some files call so, and it means the same.
          : isSocketUrl(_url.text) && _saved != null && isSocketUrl(_saved!.url)
          ? _saved!.method
          : socketMethod,
      url: _url.text.trim(),
      headers: (widget.draft.captured ? withoutEncoding(_headers.text) : _headers.text).trim(),
      body: _socket
          ? _messages.body
          : switch (_bodyKind) {
              _BodyKind.none => '',
              _BodyKind.graphql => _graphqlText,
              _ => _body.text,
            },
      http1: _http1,
      takes: [
        for (final take in _takes)
          if (!take.blank) take.value,
      ],
      checks: _checks.values,
      files: !_literal || _bodyKind == _BodyKind.multipart || _bodyKind == _BodyKind.file,
    );
  }

  /// Tells which of the values to take cannot be, if there is one.
  bool _badTake(AppLocalizations t, List<Take> takes) {
    final bad = takes.where((take) => !take.valid).firstOrNull;
    if (bad == null) return false;
    setState(() => _error = Environments.isVariable(bad.name) ? t.badTake(bad.path) : t.badVariable(bad.name));
    return true;
  }

  /// The same for the checks.
  bool _badCheck(AppLocalizations t, List<Check> checks) {
    final bad = checks.where((c) => !c.valid).firstOrNull;
    if (bad == null) return false;
    setState(() => _error = badCheckText(t, bad));
    return true;
  }

  /// Keeps the request, or the changes to the one that is kept.
  Future<void> _keep() async {
    final t = AppLocalizations.of(context), now = _now;
    if (_source != null && _saved!.same(now)) return;
    if (_keepBody) return setState(() => _error = t.notText);
    if (_badTake(t, now.takes) || _badCheck(t, now.checks)) return;
    setState(() => _error = '');
    try {
      if (_graphql) checkGraphQL(_body.text, _variables.text);
      if (_socket ? _messages.misread : _bodyKind == _BodyKind.multipart && misread(_formPairs)) throw NotStorable();
      if (_source case final file?) {
        // As it reads now, or the next change would not find it.
        followKept(widget.session, await file.change(old: _saved!, to: now));
        if (!mounted) return;
      } else {
        final RequestDraft(:placed, :group) = widget.draft;
        final library = libraryOf(widget.session);
        final there = group == library.own || library.groups.any((g) => g.path == group && g.error.isEmpty);
        final source = placed && group != null && there
            ? await _place(group, now)
            : await keepFavorite(context, widget.session, now, group: group);
        if (source == null || !mounted) return;
        // At the end, maybe under a name from the dialog.
        widget.draft.keptAs(source, source.file.requests.last);
        Drafts.of(widget.session).save();
      }
      _readEnvironments();
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    }
  }

  Future<HttpSource> _place(String group, Saved now) async {
    try {
      return await addTo(group, now);
    } on FileSystemException {
      widget.draft.placed = false; // the next time, another group can be chosen
      rethrow;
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
    final t = AppLocalizations.of(context), graph = _graphql;
    try {
      final d = parseCurl(command);
      setState(() {
        _queryPairs = [];
        _headerPairs = [];
        _literal = !d.files;
        _others.clear();
        // A command knows nothing of messages, but can bring one.
        final socket = isSocketUrl(d.url);
        _load(d.method, d.url, d.headerText, socket ? '' : d.body, messages: _messages.typed);
        if (socket && d.body.isNotEmpty) _messages.add(d.body);
        _keepBody = _bodyLost = false;
        _original = '';
        _error = '';
        _part = socket && d.body.isNotEmpty
            ? _Part.messages
            : _bodyKind == _BodyKind.none
            ? _Part.query
            : _Part.body;
      });
      if (graph && graphqlFromJson(_body.text) != null) _setBodyKind(_BodyKind.graphql);
    } on CurlError catch (e) {
      setState(() => _error = t.curlPart(e.what));
    }
  }

  Future<void> _send() async {
    final d = widget.draft.from, t = AppLocalizations.of(context), session = widget.session;
    if (_sending || _open) return;
    _sending = true;
    final environment = session.prefs.environment.value, cookies = _cookies;
    final now = _now;
    if (_source != null && (_badTake(t, now.takes) || _badCheck(t, now.checks))) {
      _sending = false;
      return;
    }
    setState(() => _error = '');
    // An untouched body goes out byte for byte, compressed if it was.
    final keep =
        d != null &&
        !_socket &&
        d.request.size > 0 &&
        d.request.truncated.isEmpty &&
        !_graphql &&
        (_keepBody || now.body == _original && _original.isNotEmpty);
    var method = now.method, headers = _headers.text, body = _socket ? '' : now.body, url = now.url;
    var pieces = const <Piece>[];
    Completer<void>? opening;
    if (!keep) {
      headers = const LineSplitter()
          .convert(headers)
          .where((l) => !l.toLowerCase().startsWith('content-encoding:'))
          .join('\n');
    }
    try {
      if (!keep && _bodyKind == _BodyKind.multipart && misread(_formPairs)) throw NotStorable();
      if (_home case final file?) {
        final ready = await file.ready(
          Saved(method: method, url: url, headers: headers, body: body, files: now.files),
          environment,
          _graphql ? (_body.text, _variables.text) : null,
        );
        method = ready.method;
        (url, headers, body, pieces) = (ready.url, ready.headers, ready.body, ready.pieces);
      } else {
        headers = encodeBasic(headers);
        if (_graphql) {
          (:headers, :body) = graphqlToSend(headers, _body.text, _variables.text);
          method = 'POST';
        } else if (!keep) {
          final out = bodyToSend(headers, body, files: now.files);
          (headers, body, pieces) = (out.headers, textOf(out.pieces), piecesWithFiles(out.pieces));
        }
      }
      if (cookies != null && _withCookies) headers = cookies.add(headers, url, environment);
      final client = session.connected;
      if (isSocketUrl(url)) {
        if (!mounted) return;
        setState(() => opening = _opening = Completer());
      }
      final id = await client.replay(
        method: method == socketMethod && !isSocketUrl(url) ? 'GET' : method,
        url: url,
        headers: headers,
        body: keep ? '' : body,
        pieces: keep ? const [] : pieces,
        bodyFrom: keep ? d.id : 0,
        http1: _http1,
        givenUp: opening?.future,
      );
      if (cookies != null) unawaited(cookies.follow(session, client, id, url, environment));
      if (d != null && isSocket(d) && isSocketUrl(url)) session.reopened[id] = d.id;
      if (_source case final source? when !isSocketUrl(url)) {
        followUp(
          t,
          session,
          id,
          source,
          environment: environment,
          saved: _saved!.same(now) ? _saved : null,
          takes: now.takes,
        );
      }
      if (!mounted || (opening?.isCompleted ?? false)) {
        if (isSocketUrl(url)) unawaited(client.closeSocket(id).catchError((_) {}));
        return;
      }
      setState(() {
        _sent = id;
        _answer = null;
        _sentBy = client;
        _sentSocket = isSocketUrl(url);
        _checks.sent(client, id, _source == null || isSocketUrl(url) ? const [] : now.checks);
      });
    } on EngineError catch (e) {
      if (mounted && !(opening?.isCompleted ?? false)) setState(() => _error = e.message);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e) ?? (e is IOException ? t.goneNow : null);
      if (problem == null) rethrow;
      if (mounted && !(opening?.isCompleted ?? false)) setState(() => _error = problem); // what was typed stays
    } finally {
      _opening = null;
      if (mounted) setState(() => _sending = false);
    }
  }

  /// A message with the values of its variables.
  String _readyMessage(String text) {
    final ready = _home?.readyMessage(text, widget.session.prefs.environment.value) ?? text;
    if (ready != text) _asTyped[ready] = text;
    return ready;
  }

  Future<void> _say(String text) async {
    final t = AppLocalizations.of(context), id = _sent;
    if (_saying || !_connected || id == null) return;
    _saying = true;
    setState(() => _error = '');
    try {
      await widget.session.connected.sendMessage(id, _readyMessage(text));
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e) ?? (e is IOException ? t.goneNow : null);
      if (problem == null) rethrow;
      if (mounted) setState(() => _error = problem);
    } finally {
      _saying = false;
    }
  }

  void _keepMessage(String text) {
    _messages.add(_asTyped[text] ?? text);
    setState(() => _part = _Part.messages);
  }

  Future<void> _disconnect(int id) async {
    try {
      await widget.session.client?.closeSocket(id);
    } on EngineError {
      // It was closed meanwhile.
    } on IOException {
      // The session reports a lost engine.
    }
  }

  static const _methodWidth = 100.0, _menuEdge = 4.0;

  Widget _methodField(AppLocalizations t, Palette p) {
    if (_socket || _graphql) {
      return Container(
        width: _methodWidth,
        height: Sizes.control,
        alignment: Alignment.center,
        decoration: BoxDecoration(color: p.raised, borderRadius: Sizes.radius),
        child: Text(_socket ? 'WebSocket' : 'GraphQL', style: Type.strong.copyWith(color: p.accent)),
      );
    }
    final method = _now.method;
    // The menu is as wide as the field, and only the field is coloured.
    const inside = _methodWidth - 2 * _menuEdge;
    return SizedBox(
      width: _methodWidth,
      height: Sizes.control,
      child: MenuAnchor(
        consumeOutsideTap: true,
        alignmentOffset: const Offset(0, 4),
        style: const MenuStyle(padding: WidgetStatePropertyAll(EdgeInsets.all(_menuEdge))),
        menuChildren: [
          // A captured request may have one that is not among them.
          for (final m in {...requestMethods, method})
            Semantics(
              selected: m == method,
              child: MenuItemButton(
                style: ButtonStyle(
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  minimumSize: const WidgetStatePropertyAll(Size(inside, 26)),
                  maximumSize: const WidgetStatePropertyAll(Size(inside, 26)),
                  padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10 - _menuEdge)),
                  backgroundColor: m == method ? WidgetStatePropertyAll(p.raised) : null,
                ),
                onPressed: () => setState(() {
                  _asSocket = false;
                  _method.text = m;
                }),
                child: Text(m, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.small),
              ),
            ),
        ],
        builder: (_, menu, _) => Tooltip(
          message: t.method,
          child: Semantics(
            button: true,
            child: Material(
              color: p.raised,
              borderRadius: Sizes.radius,
              child: InkWell(
                onTap: () => menu.isOpen ? menu.close() : menu.open(),
                hoverColor: p.hover,
                borderRadius: Sizes.radius,
                mouseCursor: SystemMouseCursors.basic,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 10),
                  child: Row(
                    children: [
                      Expanded(
                        child: Text(
                          method,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: Type.small.merge(Type.strong).copyWith(color: (p.methods[method] ?? p.otherMethod).$2),
                        ),
                      ),
                      Icon(CupertinoIcons.chevron_down, size: 9, color: p.faint),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _authView(AppLocalizations t, Palette p) {
    final names = {
      AuthKind.none: t.noAuth,
      AuthKind.bearer: 'Bearer Token',
      AuthKind.basic: 'Basic Auth',
      if (_auth == AuthKind.other) AuthKind.other: t.otherAuth,
    };
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      children: [
        Align(
          alignment: Alignment.centerLeft,
          child: Choice<AuthKind>(
            filled: true,
            tooltip: t.authorization,
            value: _auth,
            options: [for (final MapEntry(:key, :value) in names.entries) (key, value)],
            onChoose: _setAuth,
          ),
        ),
        const SizedBox(height: 10),
        ...switch (_auth) {
          AuthKind.none => const [],
          AuthKind.other => [Text(t.authElsewhere, style: Type.small.copyWith(color: p.faint))],
          AuthKind.bearer => [Field(controller: _token, hint: 'Token', mono: true)],
          AuthKind.basic => [
            Row(
              children: [
                Expanded(
                  child: Field(controller: _user, hint: t.userName, mono: true),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Field(controller: _password, hint: t.password, mono: true),
                ),
              ],
            ),
          ],
        },
      ],
    );
  }

  /// A table, or the text that it stands for.
  Widget _pairsView(
    AppLocalizations t, {
    required List<Pair> pairs,
    required ValueChanged<List<Pair>> onChanged,
    required TextEditingController text,
    String hint = '',
    bool files = false,
    bool asText = false,
  }) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(
        child: _asText || asText
            ? Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
                child: Field(controller: text, hint: hint, mono: true, fill: true),
              )
            : PairTable(key: ValueKey((text, files)), pairs: pairs, onChanged: onChanged, files: files),
      ),
      Align(
        alignment: Alignment.centerRight,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
          child: TextButton(
            onPressed: asText ? null : () => setState(() => _asText = !_asText),
            child: Text(_asText || asText ? t.asTable : t.asText),
          ),
        ),
      ),
    ],
  );

  Future<void> _chooseFile() async {
    final path = await pickFile();
    if (path != null && mounted) _file.text = path;
  }

  Widget _bodyView(AppLocalizations t, Palette p) {
    final cut = widget.draft.from?.request.truncated.isNotEmpty ?? false;
    if (_keepBody) {
      return Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 16, 0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.bodyKept(formatSize(widget.draft.from!.request.size))),
            const SizedBox(height: 4),
            TextButton(
              onPressed: () => setState(() {
                _keepBody = false;
                _bodyKind = _BodyKind.text;
              }),
              child: Text(t.bodyReplace),
            ),
          ],
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 0, 12, 6),
          child: Row(
            children: [
              Expanded(
                child: Segments(
                  options: [
                    (_BodyKind.none, t.noBodyToSend),
                    (_BodyKind.json, t.json),
                    (_BodyKind.graphql, 'GraphQL'),
                    (_BodyKind.form, t.form),
                    (_BodyKind.multipart, t.formWithFiles),
                    (_BodyKind.text, t.text),
                    (_BodyKind.file, t.oneFile),
                  ],
                  selected: _bodyKind,
                  onSelect: _setBodyKind,
                ),
              ),
              if (_bodyKind == _BodyKind.graphql) TextButton(onPressed: () => _layOutQuery(t), child: Text(t.layOut)),
              if (_bodyKind == _BodyKind.json)
                TextButton(
                  onPressed: () {
                    final text = indentWithNames(_body.text);
                    setState(() => _error = text == null ? t.notJson : '');
                    if (text != null) _body.text = text;
                  },
                  child: Text(t.layOut),
                ),
            ],
          ),
        ),
        Expanded(
          child: switch (_bodyKind) {
            _BodyKind.none =>
              cut || _bodyLost
                  ? Center(
                      child: Text(cut ? t.bodyCut : t.bodyLost, style: TextStyle(color: p.faint)),
                    )
                  : const SizedBox(),
            _BodyKind.form => _pairsView(t, pairs: _formPairs, onChanged: _setForm, text: _body),
            _BodyKind.multipart => _pairsView(
              t,
              pairs: _formPairs,
              onChanged: _setMultipart,
              text: _body,
              files: true,
              asText: multipartPairs(_body.text) == null,
            ),
            _BodyKind.file => Align(
              alignment: Alignment.topCenter,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(12, 0, 12, 0),
                child: Row(
                  children: [
                    Expanded(
                      child: Field(controller: _file, hint: t.filePath, mono: true),
                    ),
                    if (hasFileDialogs) ...[
                      const SizedBox(width: 6),
                      TextButton(onPressed: () => unawaited(_chooseFile()), child: Text(t.choose)),
                    ],
                  ],
                ),
              ),
            ),
            _BodyKind.graphql => _queryView(t),
            _ => Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
              child: Field(controller: _body, mono: true, fill: true),
            ),
          },
        ),
      ],
    );
  }

  /// The query, and beside it the variables. They are above each other where
  /// there is little room.
  Widget _queryView(AppLocalizations t) => Padding(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
    child: LayoutBuilder(
      builder: (_, box) {
        final beside = box.maxWidth > 520;
        return Flex(
          direction: beside ? Axis.horizontal : Axis.vertical,
          children: [
            Expanded(
              flex: 3,
              child: Field(controller: _body, hint: 'query { … }', mono: true, fill: true),
            ),
            const SizedBox.square(dimension: 8),
            Expanded(
              flex: 2,
              child: Field(controller: _variables, hint: '${t.queryVariables} {"id": 1}', mono: true, fill: true),
            ),
          ],
        );
      },
    ),
  );

  void _layOutQuery(AppLocalizations t) {
    final empty = _variables.text.trim().isEmpty, variables = empty ? '' : indentWithNames(_variables.text);
    setState(() => _error = variables == null ? t.notJson : '');
    _body.text = formatGraphQL(_body.text, exact: true);
    if (variables != null) _variables.text = variables;
  }

  Widget _takesView(AppLocalizations t, Palette p) => ListView(
    padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
    children: [
      for (final take in _takes)
        Padding(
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
        ),
      Align(
        alignment: Alignment.centerLeft,
        child: Tooltip(
          message: t.takesHelp,
          child: TextButton(
            onPressed: () => setState(() => _takes.add(TakeFields(const Take('', ''), _typed))),
            child: Text(t.addTake),
          ),
        ),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), sent = _sent;
    final parts = [
      (_Part.query, t.query),
      (_Part.auth, t.authorization),
      (_Part.headers, t.headers),
      if (_socket) (_Part.messages, t.savedMessages) else (_Part.body, t.body),
      if (!_socket && _source != null) (_Part.takes, t.takes),
      if (!_socket && _source != null) (_Part.checks, '${t.checks}${_checks.outcome}'),
    ];
    final part = parts.any((o) => o.$1 == _part) ? _part : _Part.query;
    int count(List<Pair> pairs) => pairs.where((e) => e.on && !e.blank).length;
    final counts = {
      _Part.query: count(_queryPairs),
      _Part.headers: count(_headerPairs),
      _Part.messages: _messages.rows.length,
      _Part.takes: _takes.length,
      _Part.checks: _checks.outcome.isEmpty ? _checks.rows.length : 0,
    }..removeWhere((_, n) => n == 0);
    void run(Future<void> f) => unawaited(f);
    // The tab lies above, and may only change between two frames.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      final (host, path) = splitUrl(_url.text.trim());
      final name = widget.draft.name, operation = _graphql ? operationOf(_body.text) : '';
      widget.draft.describe(
        _socket
            ? 'WS'
            : _graphql
            ? 'GQL'
            : _now.method,
        name.isNotEmpty
            ? name
            : operation.isNotEmpty
            ? operation
            : (path.length > 1 ? path : host),
        blank:
            _saved == null &&
            name.isEmpty &&
            !widget.draft.captured &&
            _sent == null &&
            const {'', 'https://', 'wss://'}.contains(_url.text.trim()) &&
            _headers.text.isEmpty &&
            _body.text.isEmpty &&
            _messages.rows.isEmpty &&
            (_graphql ? _variables.text.isEmpty : _method.text == 'GET'),
        changed: _saved != null && !_saved!.same(_now),
      );
      final now = _written;
      if (widget.draft.written?.same(now) ?? false) return;
      widget.draft.written = now;
      Drafts.of(widget.session).save();
    });

    final request = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(9, 8, 9, 8),
          child: Row(
            children: [
              Expanded(
                child: Segments(
                  options: parts,
                  selected: part,
                  counts: counts,
                  onSelect: (v) => setState(() => _part = v),
                ),
              ),
              TextButton(onPressed: () => run(_paste()), child: Text(t.pasteCurl)),
              const SizedBox(width: 6),
              TextButton(
                onPressed: _source != null && _saved!.same(_now) ? null : () => run(_keep()),
                child: Text(t.save),
              ),
            ],
          ),
        ),
        Expanded(
          child: switch (part) {
            _Part.query => PairTable(pairs: _queryPairs, onChanged: _setQuery),
            _Part.auth => _authView(t, p),
            _Part.headers => Column(
              children: [
                Expanded(
                  child: _pairsView(
                    t,
                    pairs: _headerPairs,
                    onChanged: _setHeaders,
                    text: _headers,
                    hint: 'Accept: application/json',
                  ),
                ),
                _cookieLine(t, p),
              ],
            ),
            _Part.body => _bodyView(t, p),
            _Part.takes => _takesView(t, p),
            _Part.checks => ChecksView(rows: _checks),
            _Part.messages => KeptMessagesView(rows: _messages, onSend: _connected ? (text) => run(_say(text)) : null),
          },
        ),
      ],
    );

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.enter, meta: true): () => run(_send()),
        const SingleActivator(LogicalKeyboardKey.enter, control: true): () => run(_send()),
        Command.favorite.activator: () => run(_keep()),
      },
      child: Focus(
        focusNode: widget.draft.focus,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
              child: Row(
                children: [
                  _methodField(t, p),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Field(
                      controller: _url,
                      hint: _socket ? 'wss://' : 'https://',
                      mono: true,
                      focusNode: _urlFocus,
                      // A whole command pasted here is taken apart.
                      onChanged: (v) {
                        if (RegExp(r'^\s*curl\s').hasMatch(v)) run(_fromField(v));
                      },
                      onSubmitted: (_) => run(_send()),
                    ),
                  ),
                  const SizedBox(width: 8),
                  if (_open)
                    OutlinedButton(
                      onPressed: () {
                        // The record of one that is given up may take longer to end.
                        setState(() => _sentSocket = false);
                        run(_disconnect(_sent!));
                      },
                      child: Text(t.disconnect),
                    )
                  else if (_opening case final opening? when !opening.isCompleted)
                    OutlinedButton(onPressed: () => setState(opening.complete), child: Text(t.disconnect))
                  else
                    FilledButton(
                      onPressed: _sending ? null : () => run(_send()),
                      child: Text(_socket ? t.connectStep : t.send),
                    ),
                ],
              ),
            ),
            if ((_home, _environments) case (final source?, final all?)) _environment(t, p, source, all),
            if (_error.isNotEmpty)
              Padding(
                padding: const EdgeInsets.fromLTRB(14, 6, 12, 0),
                child: Text(
                  _error,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: Type.small.copyWith(color: p.danger),
                ),
              ),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) {
                  final room = box.maxHeight - Sizes.gap;
                  // Enough for all that stands above and below the contents.
                  final least = max(room / 4, min(room / 2, 130.0));
                  final first = (room * _share).clamp(least, room - least).toDouble();
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SizedBox(height: first, child: request),
                      ColoredBox(
                        color: p.band,
                        child: Gutter(
                          axis: Axis.vertical,
                          onDrag: (by) => setState(() => _share = ((first + by) / room).clamp(.1, .9)),
                        ),
                      ),
                      Expanded(
                        child: sent == null
                            ? const SizedBox()
                            : ListenableBuilder(
                                listenable: widget.session,
                                builder: (_, _) => DetailPane(
                                  key: ValueKey(sent),
                                  session: widget.session,
                                  id: sent,
                                  tools: MessageTools(
                                    text: _message,
                                    ready: _readyMessage,
                                    keep: _socket ? _keepMessage : null,
                                  ),
                                  onAnswer: (d) {
                                    if (!mounted || d.id != _sent) return;
                                    setState(() => _answer = d);
                                    if (widget.session.client case final client?) run(_checks.compare(client, d));
                                  },
                                ),
                              ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
