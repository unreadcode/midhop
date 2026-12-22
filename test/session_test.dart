@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:shunt/engine/client.dart';
import 'package:shunt/engine/launcher.dart';
import 'package:shunt/engine/models.dart';
import 'package:shunt/engine/session.dart';

/// Runs against the real engine; build it first (see CLAUDE.md).
void main() {
  final engine = File('bin/shunt');

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 500 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue, reason: 'timed out');
  }

  test(
    'list, filter, live response, refusal without trust, and a lost engine',
    () async {
      final home = Directory('/tmp').createTempSync('shunt-ui-');
      addTearDown(() => home.deleteSync(recursive: true));
      final process = await Process.start(
        engine.absolute.path,
        ['serve', '--listen', '127.0.0.1:0', '--upstream', 'direct'],
        environment: {'SHUNT_HOME': home.path},
      );
      addTearDown(process.kill);
      await until(() => File('${home.path}/control.sock').existsSync());

      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final more = Completer<void>();
      server.listen((r) async {
        if (r.uri.path == '/live') {
          r.response
            ..bufferOutput = false
            ..headers.contentType = ContentType('text', 'event-stream')
            ..write('data: 1\n\n');
          await more.future;
          r.response.write('data: 2\n\n');
        } else {
          r.response
            ..statusCode = r.uri.path == '/bad' ? 500 : 200
            ..headers.contentType = ContentType.json
            ..write('{"n":1}');
        }
        await r.response.close();
      });

      final session = EngineSession(EngineLauncher(environment: {'SHUNT_HOME': home.path}));
      addTearDown(session.dispose);
      // The socket file may exist a moment before the engine answers.
      await until(() => home.listSync().any((f) => f.path.endsWith('ca.key')));
      await session.connect();
      expect(session.phase, Phase.ready);
      expect(session.status!.managed, isFalse);
      session.show(0, 20);

      final http = HttpClient()..findProxy = (_) => 'PROXY ${session.status!.address}';
      addTearDown(() => http.close(force: true));
      Future<HttpClientResponse> fetch(String path) async =>
          (await http.getUrl(Uri.parse('http://127.0.0.1:${server.port}$path'))).close();
      for (final path in ['/a', '/b', '/bad']) {
        await (await fetch(path)).drain<void>();
      }
      await until(() => session.total == 3 && (session.row(2)?.done ?? false));
      expect([for (var i = 0; i < 3; i++) session.row(i)!.status], [200, 200, 500]);

      session.setFilter(const Filter(only: 'error'));
      await until(() => session.total == 1);
      expect(session.row(0)!.url, endsWith('/bad'));

      expect(session.groups.total, 1, reason: 'the sidebar counts what the filter lets through');
      expect(session.groups.hosts.single.name, '127.0.0.1:${server.port}');

      session.setFilter(const Filter(host: 'other.test'));
      await until(() => session.total == 0);

      session.setFilter(const Filter());
      session.clear();
      await until(() => session.total == 0);
      final live = await fetch('/live');
      await until(() => session.total == 1 && session.row(0) != null);
      final id = session.row(0)!.id;
      Future<String> body() async => utf8.decode((await session.client!.body(id, response: true, limit: 1000)).bytes);
      while (await body() != 'data: 1\n\n') {
        await Future<void>.delayed(const Duration(milliseconds: 10));
      }
      expect((await session.client!.record(id)).done, isFalse);
      more.complete();
      await live.drain<void>();
      await until(() => session.row(0)!.done);
      expect(await body(), 'data: 1\n\ndata: 2\n\n');

      // A fresh certificate is never trusted, so this must change nothing.
      await expectLater(
        session.client!.setSystemProxy(true),
        throwsA(isA<EngineError>().having((e) => e.needsTrust, 'needsTrust', isTrue)),
      );

      process.kill(ProcessSignal.sigkill);
      await until(() => session.phase == Phase.stopped);
      expect(session.reason, StopReason.crashed);
    },
    skip: engine.existsSync() ? false : 'bin/shunt is not built',
    timeout: const Timeout(Duration(seconds: 40)),
  );
}
