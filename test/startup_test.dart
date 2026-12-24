@TestOn('mac-os || linux')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/launcher.dart';
import 'package:midhop/engine/session.dart';

/// Stands in for the engine, so that no system proxy is touched.
class _Engine {
  _Engine(this._server, {this.protocol = EngineSession.protocol, this.managed = true, this.trusted = true}) {
    _server.listen(_answer);
  }

  static Future<_Engine> start(
    String home, {
    int protocol = EngineSession.protocol,
    bool managed = true,
    bool trusted = true,
  }) async => _Engine(
    await HttpServer.bind(InternetAddress('$home/control.sock', type: InternetAddressType.unix), 0),
    protocol: protocol,
    managed: managed,
    trusted: trusted,
  );

  final HttpServer _server;
  final int protocol;
  final bool managed, trusted;
  String proxy = 'off', shared = '';
  final asked = <String>[];
  HttpResponse? _events;

  Map<String, Object> get _status => {
    'protocol': protocol,
    'managed': managed,
    'addr': '127.0.0.1:1',
    'upstream': 'direct',
    'system_proxy': proxy,
    'shared': shared,
  };

  void tell() => _events?.write('data: ${jsonEncode({'count': 0, 'status': _status})}\n\n');

  Future<void> stop() => _server.close(force: true);

  Future<void> _answer(HttpRequest r) async {
    final body = await utf8.decodeStream(r), response = r.response;
    if (r.method != 'GET') asked.add('${r.method} ${r.uri} $body');
    switch (r.uri.path) {
      case '/events':
        _events = response..bufferOutput = false;
        tell();
        return;
      case '/shutdown':
        await response.close();
        await stop();
        return;
      case '/shared':
        final ip = (jsonDecode(body) as Map)['ip'] as String;
        shared = ip.isEmpty ? '' : '$ip:1';
        response.write('{}');
        tell();
      case '/system-proxy':
        final j = jsonDecode(body) as Map;
        if (j['on'] == true && !trusted && j['untrusted'] != true) {
          response.statusCode = 412;
          response.write('{"error":"not trusted"}');
        } else {
          proxy = j['on'] == true ? 'on' : 'off';
          response.write('{}');
          tell();
        }
      case '/status':
        response.write(jsonEncode(_status));
      default:
        response.statusCode = 404;
        response.write('{"error":"not here"}');
    }
    await response.close();
  }
}

class _Launcher extends EngineLauncher {
  _Launcher(this.home, {this.trusted = true}) : super(environment: {'MIDHOP_HOME': home});

  final String home;
  final bool trusted;
  final started = <_Engine>[];

  @override
  String? find() => 'engine';

  @override
  bool runs(int pid) => true;

  @override
  Future<int> start(String engine) async {
    started.add(await _Engine.start(home, trusted: trusted));
    return 1;
  }
}

void main() {
  late Directory home;
  setUp(() => home = Directory('/tmp').createTempSync('midhop-start-'));
  tearDown(() => home.deleteSync(recursive: true));

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 300 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue, reason: 'timed out');
  }

  Future<(EngineSession, _Launcher)> open({bool trusted = true}) async {
    final launcher = _Launcher(home.path, trusted: trusted);
    final session = EngineSession(launcher)..capturing = true;
    addTearDown(() async {
      session.dispose();
      for (final e in launcher.started) {
        await e.stop();
      }
    });
    await session.connect();
    return (session, launcher);
  }

  test('capturing starts with the app, and again after a crash', () async {
    final (session, launcher) = await open();
    await until(() => session.status?.systemProxy == 'on');
    await launcher.started.single.stop();
    await until(() => launcher.started.length == 2 && session.status?.systemProxy == 'on');
  });

  test('the address for other devices is kept after a crash, until it is taken back', () async {
    final (session, launcher) = await open();
    await session.share('192.168.1.5');
    await until(() => session.status?.shared == '192.168.1.5:1');
    await launcher.started.single.stop();
    await until(() => launcher.started.length == 2 && session.status?.shared == '192.168.1.5:1');
    await session.share('');
    await until(() => session.status?.shared == '');
    await launcher.started.last.stop();
    await until(() => launcher.started.length == 3 && session.status?.systemProxy == 'on');
    expect(session.status!.shared, '');
  });

  test('what the user turned off stays off after a crash', () async {
    final (session, launcher) = await open();
    await until(() => session.status?.systemProxy == 'on');
    await session.capture(false);
    await until(() => session.status?.systemProxy == 'off');
    await launcher.started.single.stop();
    await until(() => launcher.started.length == 2 && session.phase == Phase.ready);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(launcher.started.last.asked, isEmpty);
  });

  test('a system proxy that another program took is left alone', () async {
    final (session, launcher) = await open();
    await until(() => session.status?.systemProxy == 'on');
    launcher.started.single
      ..proxy = 'lost'
      ..tell();
    await until(() => session.status?.systemProxy == 'lost');
    await launcher.started.single.stop();
    await until(() => launcher.started.length == 2 && session.phase == Phase.ready);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(launcher.started.last.asked, isEmpty);
  });

  test('without trust nothing is taken over, and the choice to go on is kept', () async {
    final (session, launcher) = await open(trusted: false);
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(session.takeRefusal()?.needsTrust, isTrue);
    expect(launcher.started.single.proxy, 'off');
    await session.capture(true, untrusted: true);
    await until(() => session.status?.systemProxy == 'on');
    await launcher.started.single.stop();
    await until(() => launcher.started.length == 2 && session.status?.systemProxy == 'on');
    expect(session.takeRefusal(), isNull);
  });

  test("an app's engine of another version is replaced and leaves its requests", () async {
    final old = await _Engine.start(home.path, protocol: 1);
    addTearDown(old.stop);
    final (session, launcher) = await open();
    expect(session.phase, Phase.ready);
    expect(old.asked, ['POST /shutdown?keep=1 ']);
    expect(launcher.started, hasLength(1));
  });

  test('an engine from a terminal is never ended or told to capture', () async {
    final other = await _Engine.start(home.path, protocol: 1, managed: false);
    final (session, launcher) = await open();
    expect(session.reason, StopReason.otherVersion);
    await other.stop();
    final same = await _Engine.start(home.path, managed: false);
    addTearDown(same.stop);
    await session.connect();
    await Future<void>.delayed(const Duration(milliseconds: 200));
    expect(session.phase, Phase.ready);
    expect([...other.asked, ...same.asked], isEmpty);
    expect(launcher.started, isEmpty);
  });
}
