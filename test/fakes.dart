import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart' hide Page;
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/launcher.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/session.dart';
import 'package:midhop/engine/stats.dart';
import 'package:midhop/engine/upload.dart';
import 'package:midhop/l10n/app_localizations.dart';
import 'package:midhop/ui/home.dart';
import 'package:midhop/ui/palette.dart';

/// Answers like an engine that holds one request of every sort: 1 is JSON, 2 a
/// form, 3 an event stream, 4 a WebSocket and 5 an app that pins certificates.
class FakeClient extends EngineClient {
  FakeClient() : super('/none');

  final sent = <Map<String, Object>>[];

  List<Summary> rows = [];
  final marks = <(List<int>, bool)>[];
  final released = <(int, bool, Map<String, Object>?)>[];

  @override
  Future<Uint8List> heldBody(int id) async => utf8.encode('{"n":$id}');

  @override
  Future<void> release(int id, {bool abort = false, Map<String, Object>? edit}) async {
    if (edit?['method'] == 'BAD!') throw EngineError(400, 'not a method');
    released.add((id, abort, edit));
  }

  final imported = <String>[];

  @override
  Future<(int, int, String)> import(File from) async {
    imported.add(from.path);
    return from.path.contains('bad') ? throw EngineError(400, 'this is not a HAR file') : (2, 1, '');
  }

  /// A newer release.
  Release? newest;

  @override
  Future<Release?> newer() async => gone ? throw const SocketException('gone') : newest;

  bool? recording;

  @override
  Future<Page> records(Filter filter, {required int offset, required int limit, int? find}) async {
    if (slow case final wait?) await wait;
    return Page(rows.length, rows.skip(offset).take(limit).toList(), index: rows.indexWhere((r) => r.id == find));
  }

  /// What was asked for the statistics, and the answers.
  final counted = <(Filter, StatsBy)>[];
  Stats Function(StatsBy by) figures = (by) => Stats(by, const Stat(), const []);

  @override
  Future<Stats> stats(Filter filter, StatsBy by) async {
    counted.add((filter, by));
    if (slow case final wait?) await wait;
    return gone ? throw const SocketException('gone') : figures(by);
  }

  /// Holds figures and what is sent back until it ends.
  Future<void>? slow;

  @override
  Future<void> mark(Iterable<int> ids, bool on) async => marks.add((ids.toList(), on));

  @override
  Future<void> setRecording(bool on) async => recording = on;
  List<Rule> kept = [];

  /// Set to behave like an engine that is gone.
  bool gone = false;

  /// Whether no answer comes to its end.
  bool pending = false;

  /// How long saving takes.
  Duration delay = Duration.zero;
  bool evicted = false;

  /// The server asks for a client certificate and gets none.
  bool asks = false;

  /// Further lines of the headers.
  String moreAsked = '', moreAnswered = '';
  Settings settingsNow = Settings(upstream: 'auto', passthrough: ['bank.example.com']);

  /// What every answer says.
  String text = '{"user":{"name":"Ada","tags":["admin","beta"],"active":true},"count":42}';

  @override
  Future<Detail> record(int id) async {
    if (forgot && socket != id) throw EngineError(404, 'no such request');
    final (kind, method, type) = switch (id) {
      2 => ('http', 'POST', 'application/json'),
      3 => ('http', 'GET', 'text/event-stream'),
      _ when _isSocket(id) => ('websocket', 'GET', ''),
      5 => ('event', 'TLS', ''),
      grpcId => ('http', 'POST', 'application/grpc'),
      webCallId => ('http', 'POST', 'application/grpc-web+proto'),
      _ => ('http', 'GET', 'application/json; charset=utf-8'),
    };
    return Detail.fromJson({
      'id': id,
      'kind': kind,
      'method': method,
      'url': id == 5
          ? 'https://pinned.example.com:443/'
          : 'https://api.example.com/v1/items/$id?with=a-rather-long-query-string',
      'proto': 'HTTP/2.0',
      'app': 'Safari',
      'app_path': '/Applications/Safari.app',
      'pid': 4242,
      'client': '127.0.0.1:53211',
      'server': id == 5 ? '' : '93.184.216.34:443',
      'link': {
        'id': 3,
        'at': '2026-12-23T12:55:56.500+08:00',
        'local': '127.0.0.1:9080',
        'out': '192.168.1.5:53212',
        'tls': {
          'sni': 'api.example.com',
          'alpn': ['h2', 'http/1.1'],
          'ciphers': ['TLS_AES_128_GCM_SHA256', 'TLS_AES_256_GCM_SHA384', 'TLS_CHACHA20_POLY1305_SHA256'],
          'client_version': 'TLS 1.3',
          'client_cipher': 'TLS_AES_128_GCM_SHA256',
          'version': 'TLS 1.2',
          'cipher': 'TLS_ECDHE_RSA_WITH_AES_128_GCM_SHA256',
          'proto': 'h2',
          'asked': asks,
          'cert': {
            'subject': {'cn': '*.example.com', 'c': 'US', 'st': 'California', 'l': 'Los Angeles', 'o': 'Example Inc.'},
            'issuer': {'cn': 'Example CA 2026', 'c': 'BE', 'o': 'Example CA'},
            'names': ['*.example.com', 'example.com'],
            'not_before': '2026-01-15T00:00:00Z',
            'not_after': '2027-01-15T00:00:00Z',
            'serial': 'ad893bafa68b0b7f',
            'algorithm': 'SHA256-RSA',
            'sha256': '455943cf819425761d1f950263ebf54755d8d684c25535943976f488bc79d23b',
          },
        },
      },
      'start': '2026-12-23T12:55:56.542+08:00',
      'status': id == 5
          ? 0
          : asks
          ? 403
          : 200,
      'req_header':
          ':method: $method\r\n:authority: api.example.com\r\naccept: */*\r\nauthorization: Bearer abc\r\n'
          '${id == 2 ? 'content-type: application/x-www-form-urlencoded\r\n' : ''}$moreAsked',
      'resp_header': ':status: 200\r\ncontent-type: $type\r\n$moreAnswered',
      if (id == grpcId) 'resp_trailer': 'Grpc-Status: 5\r\nGrpc-Message: no%20such%20user\r\n',
      if (id == webCallId) 'call': {'code': 7, 'message': '100% closed'},
      'error': id == 5 ? 'client rejected the TLS handshake (consider --passthrough pinned.example.com)' : '',
      'done': id != 3 && id != socket && id != opening && !pending,
      'writable': id == socket,
      'first_byte_us': 80000,
      'duration_us': 250000,
      if (id == 1) 'setup': {'at_us': 2000, 'dns_us': 12000, 'connect_us': 20000, 'tls_us': 30000},
      if (id == 2) 'reused': true,
      if (id == faultId)
        'fault': {
          'kind': 'GraphQL',
          'partial': true,
          'count': 3,
          'errors': [
            {'message': 'no such post', 'path': 'user.posts[0]', 'code': 'NOT_FOUND'},
          ],
        },
      'rules': id == 1 ? ['Test header'] : null,
      'req': {'size': id == 2 ? 27 : 0, 'stored': id == 2 ? 27 : 0},
      'resp': {'size': text.length, 'stored': text.length},
    });
  }

  @override
  Future<BodyData> body(int id, {required bool response, required int limit}) async => evicted
      ? throw EngineError(410, 'this body was removed')
      : id == grpcId
      ? BodyData(Uint8List.fromList([0, 0, 0, 0, 6, 8, 1, 0x12, 2, 104, 105]), '')
      : BodyData(utf8.encode(response ? text : (id == 2 ? 'name=Ada+L&city=Z%C3%BCrich&x' : '')), '');

  /// Messages in place of the usual ones.
  List<Message>? talk;

  @override
  Future<(int, List<Message>)> messages(int id, {required int offset, required int limit}) async =>
      talk == null ? _messages(id, offset, limit) : (talk!.length, talk!.skip(offset).take(limit).toList());

  (int, List<Message>) _messages(int id, int offset, int limit) => (
    200,
    [
      for (var i = offset; i < 200 && i < offset + limit; i++)
        Message.fromJson({
          'at_us': i * 120000,
          'op': _isSocket(id) ? 1 : 0,
          'client': _isSocket(id) && i.isEven,
          'event': _isSocket(id) ? '' : 'delta',
          'size': 30,
          'data': base64.encode(utf8.encode('{"index":$i,"text":"message $i"}')),
        }),
    ],
  );

  @override
  Future<int> replay({
    required String method,
    required String url,
    required String headers,
    String body = '',
    List<Piece> pieces = const [],
    int bodyFrom = 0,
    bool http1 = false,
    Future<void>? givenUp,
  }) async {
    if (slow case final wait?) {
      await Future.any([wait, ?givenUp?.then((_) => throw const HttpException('aborted'))]);
    }
    if (gone) throw const SocketException('gone');
    if (url.contains('refused')) throw EngineError(400, 'refused');
    sent.add({
      'method': method,
      'url': url,
      'headers': headers,
      'body': body,
      'from': bodyFrom,
      if (pieces.isNotEmpty) 'pieces': pieces,
    });
    if (url.startsWith('ws')) return stall ? opening = nextSocket : socket = nextSocket;
    return answers;
  }

  /// The record of what is sent.
  int answers = 1;

  /// Whether servers take their time to open a WebSocket, and which one waits.
  bool stall = false;
  int? opening;
  bool forgot = false; // its records

  /// The record of the next WebSocket that is opened.
  int nextSocket = socketId;
  bool _isSocket(int id) => id == 4 || id == socketId || id == nextSocket;

  /// The WebSocket that is open, and what was sent over it.
  int? socket;
  final said = <String>[];

  @override
  Future<void> sendMessage(int id, String text) async =>
      id == socket ? said.add(text) : throw EngineError(409, 'not open');

  @override
  Future<void> closeSocket(int id) async => id == opening ? opening = null : socket = null;

  @override
  Future<List<Rule>> rules() async => [for (final r in kept) Rule.fromJson(r.toJson())];

  @override
  Future<List<Rule>> saveRules(List<Rule> rules) async {
    if (gone) throw const SocketException('gone');
    if (delay > Duration.zero) await Future<void>.delayed(delay);
    return kept = rules;
  }

  @override
  Future<Settings> settings() async => settingsNow;

  @override
  Future<Settings> saveSettings(Settings s) async => gone ? throw const SocketException('gone') : settingsNow = s;

  @override
  Future<Certificate> certificate() async => Certificate.fromJson({
    'path': '/Users/me/Library/Application Support/midhop/ca.pem',
    'fingerprint': '67:93:41:68:7E:06:B5:BD:C3:B5:2E:B8:35:11:A0:F3:3D:92:B5:F7:7D:6C:98:9A:AC:BA:7D:8F:9C:88:B7:0D',
    'expires': '2036-12-22T14:05:56Z',
    'trusted': trusted,
  });

  bool trusted = false;

  @override
  Future<bool> trustCertificate() async => trusted = true;

  @override
  Future<void> untrustCertificate() async => trusted = false;

  final shares = <String>[];

  @override
  Future<void> share(String ip) async => ip == '10.0.0.9' ? throw EngineError(409, 'in use') : shares.add(ip);

  List<Device> found = [];

  @override
  Future<List<Device>> devices() async => found;

  final captured = <(bool, bool)>[];

  @override
  Future<void> setSystemProxy(bool on, {bool untrusted = false}) async {
    if (on && !trusted && !untrusted) throw EngineError(412, 'not trusted');
    captured.add((on, untrusted));
  }
}

class FakeSession extends EngineSession {
  FakeSession(this.rows, {String home = '/none'}) : super(EngineLauncher(environment: {'MIDHOP_HOME': home})) {
    fake.rows = rows;
    prefs.sources = false;
    phase = Phase.ready;
    total = rows.length;
    groups = Groups(
      total: rows.length,
      hosts: [if (rows.isNotEmpty) Group('api.example.com', rows.length)],
      apps: [
        if (rows.isNotEmpty)
          Group(
            'Safari',
            rows.length,
            path: '/Applications/Safari.app',
            hosts: [Group('api.example.com', rows.length)],
          ),
      ],
    );
    names = groups;
    status = EngineStatus.fromJson({
      'protocol': EngineSession.protocol,
      'managed': true,
      'addr': '127.0.0.1:9080',
      'upstream': 'http://127.0.0.1:7890',
      'version': 'v0.1.0',
      'system_proxy': 'lost',
    });
    unawaited(loadCertificate());
  }

  void proxy(String state, {String shared = ''}) {
    status = EngineStatus.fromJson({
      'protocol': EngineSession.protocol,
      'managed': true,
      'addr': '127.0.0.1:9080',
      'upstream': 'direct',
      'system_proxy': state,
      'shared': shared,
    });
    notifyListeners();
  }

  EngineError? _refused;

  void refuse(EngineError e) {
    _refused = e;
    notifyListeners();
  }

  @override
  EngineError? takeRefusal() {
    final e = _refused;
    _refused = null;
    return e;
  }

  final List<Summary> rows;

  final fake = FakeClient();

  @override
  EngineClient? get client => other ?? fake;

  /// The engine after another start.
  FakeClient? other;

  void changed() {
    tick++;
    notifyListeners();
  }

  @override
  EngineClient get connected => other ?? fake;

  @override
  Summary? row(int index) => index < rows.length ? rows[index] : null;

  @override
  Map<int, Summary> get loaded => {for (final r in rows) r.id: r};

  @override
  int? indexOf(int id) {
    final i = rows.indexWhere((r) => r.id == id);
    return i < 0 ? null : i;
  }

  @override
  Future<void> refresh() async {}

  void hold(List<Held> list) {
    held = list;
    notifyListeners();
  }
}

Held heldMessage(int id, {int status = 0}) => Held.fromJson({
  'id': id,
  'record': id,
  'response': status > 0,
  'method': 'POST',
  'url': 'https://api.example.com/v1/items/$id',
  'status': status,
  'header': 'Accept: */*\r\nX-A: 1\r\n',
  'size': 7,
});

/// The record of a gRPC call that failed.
const grpcId = 60;

/// The record of a gRPC-Web call that failed.
const webCallId = 63;

/// The record of a GraphQL query that was answered in part.
const faultId = 61;

/// The record of a WebSocket that is opened from here.
const socketId = 62;

Summary record(
  int id,
  int status, {
  bool done = true,
  String error = '',
  bool marked = false,
  String app = 'Safari',
  String method = 'GET',
  String type = 'application/json',
  int grpc = 0,
  String op = '',
  String? url,
  String kind = 'http',
  int start = 0,
  int firstByte = 80000,
  int duration = 250000,
  Map<String, int>? setup,
  String fault = '',
  String faultText = '',
}) => Summary.fromJson({
  'id': id,
  'kind': kind,
  'start_ms': start,
  'method': method,
  'url': url ?? 'https://api.example.com/v1/items/$id?with=a-rather-long-query-string',
  'op': op,
  'status': status,
  'grpc': grpc,
  'type': type,
  'resp_size': 123456,
  'server': '93.184.216.34:443',
  'first_byte_us': firstByte,
  'duration_us': duration,
  'setup': ?setup,
  'fault': fault,
  'fault_text': faultText,
  'done': done,
  'error': error,
  'app': app,
  'marked': marked,
});

Future<void> pump(WidgetTester tester, EngineSession s, Locale locale, Brightness b, Size size) async {
  tester.view
    ..devicePixelRatio = 1
    ..physicalSize = size;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    MaterialApp(
      locale: locale,
      theme: buildTheme(b),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Home(session: s),
    ),
  );
  await tester.pump();
}

/// Finds a button by its tooltip, which may name a key as well.
Finder tip(String name) => find.byTooltip(RegExp('^${RegExp.escape(name)}(  .+)?\$'));

/// Makes a new request with the dialog, which is open already if [asked].
Future<void> newRequest(
  WidgetTester tester, {
  String name = '',
  String kind = 'HTTP',
  String method = '',
  String group = '',
  bool asked = false,
}) async {
  if (!asked) {
    await tester.tap(tip('New request').first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(MenuItemButton, kind));
  }
  await tester.pumpAndSettle();
  final dialog = find.byType(AlertDialog);
  Finder within(Finder f) => find.descendant(of: dialog, matching: f);
  if (method.isNotEmpty) await tester.tap(within(find.text(method)));
  if (group.isNotEmpty) await tester.tap(within(find.text(group)));
  await tester.enterText(within(find.byType(TextField)), name);
  await tester.tap(within(find.widgetWithText(FilledButton, 'Create')));
  await tester.pumpAndSettle();
}
