import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/code.dart';
import '../engine/condition.dart';
import '../engine/curl.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/request_parts.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'compare.dart';
import 'compose.dart';
import 'favorites.dart';
import 'keep_many.dart';
import 'rules.dart';
import 'settings.dart';
import 'stats.dart';
import 'window.dart';

/// A captured request as a command.
String curlOf(Detail d, BodyData? body) =>
    toCurl(method: d.method, url: d.url, headers: _fieldsOf(d, body), body: editableBody(d.request, body));

/// A captured request as a program.
String codeOf(Language language, Detail d, BodyData? body) =>
    toCode(language, method: d.method, url: d.url, headers: _fieldsOf(d, body), body: editableBody(d.request, body));

List<(String, String)> _fieldsOf(Detail d, BodyData? body) => [
  for (final h in fieldsToSend(d, parseHeaders(d.requestHeader)))
    // The body is given as it was before it was compressed.
    if (h.$1.toLowerCase() != 'content-encoding' || (body?.encoding ?? '').isNotEmpty) h,
];

/// What can be done with captured requests. The keys, the context menu and
/// the buttons of the detail all end here.
class RequestActions {
  RequestActions(BuildContext context, this.session)
    : _navigator = Navigator.of(context),
      _messenger = ScaffoldMessenger.of(context),
      _t = AppLocalizations.of(context);

  final EngineSession session;

  // The widget that offered the action may be gone when it ends.
  final NavigatorState _navigator;
  final ScaffoldMessengerState _messenger;
  final AppLocalizations _t;

  BuildContext? get _context => _navigator.mounted ? _navigator.context : null;

  void say(String text) {
    if (!_messenger.mounted) return;
    _messenger
      ..clearSnackBars()
      ..showSnackBar(SnackBar(content: Text(text), duration: const Duration(seconds: 3)));
  }

  Future<void> _try(Future<void> Function(EngineClient client) work, {String Function(String)? failed}) async {
    final client = session.client;
    if (client == null) return;
    try {
      await work(client);
    } on EngineError catch (e) {
      say(failed == null ? e.message : failed(e.message));
    } on FileSystemException catch (e) {
      say((failed ?? _t.exportFailed)(e.message));
    } on IOException {
      // The session reports a lost engine.
    }
  }

  static const _all = 1 << 40; // of a body; the engine keeps far less

  Future<BodyData?> _requestBody(EngineClient client, Detail d) async =>
      d.request.size == 0 ? null : await client.body(d.id, response: false, limit: editLimit);

  Future<void> resendAll(Iterable<int> ids) => _try((client) async {
    final list = ids.toList()..sort();
    for (final id in list) {
      final d = await client.record(id);
      // Several WebSockets at once would only stay open unseen.
      if (d.kind != 'http' && !(d.kind == 'websocket' && list.length == 1)) continue;
      final sent = await resend(session, d);
      if (list.length == 1 && sent != null) session.select(sent);
    }
  });

  Future<void> edit(int id) => _try((client) async {
    final d = await client.record(id);
    if (d.kind != 'http' && d.kind != 'websocket') return;
    final body = isSocket(d) ? null : await _requestBody(client, d);
    compose(session, from: d, body: body);
  });

  /// Keeps a request with the favourites.
  Future<void> favorite(int id) => _try((client) async {
    final d = await client.record(id);
    if (d.kind != 'http' && d.kind != 'websocket') return;
    final request = savedOf(d, isSocket(d) ? null : await _requestBody(client, d));
    if (request == null) return say(_t.notText);
    if (_context case final context? when context.mounted) {
      if (await keepFavorite(context, session, request) != null) say(_t.favoriteAdded);
    }
  });

  /// Keeps several requests with the favourites at once.
  Future<void> favoriteAll(Set<int> ids) async {
    if (ids.length == 1) return favorite(ids.single);
    if (_context case final context? when ids.isNotEmpty && context.mounted) {
      if (await showKeepMany(context, session, ids)) say(_t.favoriteAdded);
    }
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    say(_t.copied);
  }

  Future<void> copyUrls(Iterable<int> ids) => _try((client) async {
    final urls = <String>[];
    for (final id in ids.toList()..sort()) {
      urls.add((await client.record(id)).url);
    }
    if (urls.isNotEmpty) await _copy(urls.join('\n'));
  });

  Future<void> copyCurl(int id) => _try((client) async {
    final d = await client.record(id);
    if (d.kind == 'http') await _copy(curlOf(d, await _requestBody(client, d)));
  });

  Future<void> copyCode(int id, Language language) => _try((client) async {
    final d = await client.record(id);
    if (d.kind == 'http') await _copy(codeOf(language, d, await _requestBody(client, d)));
  });

  Future<void> copyResponse(int id) => _try((client) async {
    final b = await client.body(id, response: true, limit: shownLimit);
    if (b.problem.isNotEmpty) return say(b.problem);
    if (b.encoding.isNotEmpty || looksBinary(b.bytes)) return say(_t.notText);
    await _copy(decodeText(b.bytes));
  });

  Future<void> mark(Iterable<int> ids, bool on) => _try((client) async {
    if (ids.isNotEmpty) await client.mark(ids, on);
  });

  Future<void> pause() => _try((client) => client.setRecording(session.status?.paused ?? false));

  Future<void> compare(Iterable<int> ids) => _try((client) async {
    if (ids.length != 2) return say(_t.compareHelp);
    final [a, b] = ids.toList()..sort();
    final sides = await Future.wait([Side.load(client, a), Side.load(client, b)]);
    if (_context case final context? when context.mounted) {
      await showCompare(context, session.prefs, sides[0], sides[1]);
    }
  });

  void only({String? host, String? app}) => session.setFilter(session.filter.copyWith(host: host, app: app));

  /// Hiding adds a line to the filter form, where it can be seen and taken
  /// back.
  void hide(FilterField field, String value) {
    final f = session.filter;
    session
      ..setFilter(
        f.copyWith(
          host: field == FilterField.host && f.host == value ? '' : null,
          app: field == FilterField.app && f.app == value ? '' : null,
        ),
      )
      ..addCondition(Condition(field: field, op: Op.equalsNot, value: value));
  }

  Future<void> dontDecrypt(String host) => _try((client) async {
    final s = await client.settings();
    await client.saveSettings(s.copyWith(passthrough: [...s.passthrough, if (!s.passthrough.contains(host)) host]));
    passthroughAdded(host);
    say(_t.willNotDecrypt(host));
  });

  Future<void> addRule(Rule rule) => _try((_) async {
    if (_context case final context? when context.mounted) await showRules(context, session, add: rule);
  });

  static String _now() => DateTime.now().toIso8601String().substring(0, 19).replaceAll(':', '-');

  /// Saves the requests that the filter lets through, or only some.
  Future<void> export([Iterable<int>? ids]) => _try((client) async {
    final path = await pickSave('Midhop ${_now()}.har');
    if (path == null) return;
    await client.export(session.filter, File(path), ids: ids);
    say(_t.exported(path));
  });

  /// Adds the requests of a HAR file to the list.
  Future<void> import() => _try((client) async {
    final path = await pickFile();
    if (path == null) return;
    final (count, first, problem) = await client.import(File(path));
    session.select(first);
    say(problem.isEmpty ? _t.imported(count) : _t.importedPartly(count, problem));
  }, failed: _t.importFailed);

  Future<(String, Detail)?> _saveBody(EngineClient client, int id, {bool response = true, bool raw = false}) async {
    final d = await client.record(id), header = response ? d.responseHeader : d.requestHeader;
    final path = await pickSave(
      raw ? '${response ? 'response' : 'request'} $id.txt' : fileName(d.url, contentType(header)),
    );
    if (path == null) return null;
    final b = await client.body(id, response: response, limit: _all);
    await File(path).writeAsBytes(raw ? wireBytes(header, b.bytes) : b.bytes);
    return (path, d);
  }

  /// Saves a body, or all of a message if [raw].
  Future<void> saveBody(int id, {bool response = true, bool raw = false}) => _try((client) async {
    final saved = await _saveBody(client, id, response: response, raw: raw);
    if (saved != null) say(_t.exported(saved.$1));
  });

  /// Keeps an answer as a file to edit, and gives that from now on.
  Future<void> answerFromCopy(int id) => _try((client) async {
    final saved = await _saveBody(client, id);
    if (saved == null) return;
    final (path, d) = saved;
    await addRule(
      Rule(
        method: d.method,
        url: withoutQuery(d.url),
        file: path,
        status: const {204, 304}.contains(d.status) || d.status < 200 ? 0 : d.status,
        type: contentType(d.responseHeader),
      ),
    );
  });
}

String withoutQuery(String url) => url.split('?').first;

/// The items for a click on one request, or on several chosen ones.
List<Widget> requestMenu(BuildContext context, EngineSession session, Summary r, Set<int> ids) {
  final t = AppLocalizations.of(context), a = RequestActions(context, session);
  Widget item(String label, void Function()? run, [Command? command]) =>
      MenuItemButton(onPressed: run, shortcut: command?.activator, child: Text(label));
  Widget sub(String label, List<Widget> items) => SubmenuButton(menuChildren: items, child: Text(label));
  const line = Divider(height: 9);
  void go(Future<void> f) => unawaited(f);

  final http = r.kind == 'http', socket = r.kind == 'websocket', id = r.id;
  if (ids.length > 1) {
    return [
      item(t.compare, ids.length == 2 ? () => go(a.compare(ids)) : null, Command.compare),
      item(t.mark, () => go(a.mark(ids, true)), Command.mark),
      item(t.unmark, () => go(a.mark(ids, false))),
      line,
      item(t.resend, () => go(a.resendAll(ids)), Command.resend),
      item('${t.addFavorite}…', () => go(a.favoriteAll(ids)), Command.favorite),
      item(t.copyUrl, () => go(a.copyUrls(ids)), Command.copyUrl),
      if (hasFileDialogs) item(t.exportChosen, () => go(a.export(ids))),
      line,
      item('${t.statistics}…', () => go(showStats(context, session))),
    ];
  }
  final host = hostOf(r.url), bare = withoutQuery(r.url);
  Rule rule(RuleKind kind) => Rule(kind: kind, method: kind == RuleKind.header ? '' : r.method, url: bare);
  return [
    if (http || socket) ...[
      item(socket ? t.connectAgain : t.resend, () => go(a.resendAll([id])), Command.resend),
      item(socket ? t.editConnect : t.editResend, () => go(a.edit(id)), Command.editResend),
      item('${t.addFavorite}…', () => go(a.favorite(id)), Command.favorite),
      line,
    ],
    item(r.marked ? t.unmark : t.mark, () => go(a.mark([id], !r.marked)), Command.mark),
    sub(t.copy, [
      item(t.copyUrl, () => go(a.copyUrls([id])), Command.copyUrl),
      if (http) item(t.copyCurl, () => go(a.copyCurl(id)), Command.copyCurl),
      if (http) sub(t.copyCode, [for (final l in Language.values) item(l.title, () => go(a.copyCode(id, l)))]),
      if (http) item(t.copyResponse, () => go(a.copyResponse(id))),
    ]),
    if (hasFileDialogs && http)
      sub(t.save, [
        item(t.saveResponse, () => go(a.saveBody(id))),
        item(t.exportHar, () => go(a.export([id]))),
      ]),
    line,
    if (host.isNotEmpty) ...[
      item(t.showOnly(host), () => a.only(host: host)),
      item(t.hideAll(host), () => a.hide(FilterField.host, host)),
    ],
    if (r.app.isNotEmpty) ...[
      item(t.showOnly(r.app), () => a.only(app: r.app)),
      item(t.hideAll(r.app), () => a.hide(FilterField.app, r.app)),
    ],
    line,
    if (http)
      sub(t.newRule, [
        if (hasFileDialogs) item(t.answerFromCopy, () => go(a.answerFromCopy(id))),
        for (final k in RuleKind.values) item(ruleName(t, k), () => go(a.addRule(rule(k)))),
      ]),
    if (r.url.startsWith('https:'))
      item(t.dontDecrypt(hostWithoutPort(host)), () => go(a.dontDecrypt(hostWithoutPort(host)))),
    item('${t.statistics}…', () => go(showStats(context, session))),
  ];
}
