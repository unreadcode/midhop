@TestOn('mac-os || linux')
library;

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/upload.dart';
import 'package:midhop/engine/request_parts.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/condition.dart';
import 'package:midhop/engine/http_file.dart';
import 'package:midhop/engine/launcher.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/run.dart';
import 'package:midhop/engine/session.dart';
import 'package:midhop/engine/stats.dart';
import 'package:midhop/engine/take.dart';

/// Runs against the real engine; build it first (see CLAUDE.md).
void main() {
  final engine = File('bin/midhop');

  Future<void> until(bool Function() ok) async {
    for (var i = 0; i < 500 && !ok(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(ok(), isTrue, reason: 'timed out');
  }

  test('a WebSocket whose server does not answer can be given up', () async {
    final home = Directory('/tmp').createTempSync('midhop-ui-');
    addTearDown(() => home.deleteSync(recursive: true));
    final process = await Process.start(
      engine.absolute.path,
      ['serve', '--listen', '127.0.0.1:0', '--upstream', 'direct'],
      environment: {'MIDHOP_HOME': home.path},
    );
    addTearDown(() {
      process.kill();
      return process.exitCode; // it still cleans up in the folder
    });
    await until(() => File('${home.path}/control.sock').existsSync());
    final silent = await ServerSocket.bind('127.0.0.1', 0);
    addTearDown(silent.close);
    final reached = Completer<void>(), givenUp = Completer<void>();
    silent.listen((_) => reached.isCompleted ? null : reached.complete());

    final client = EngineClient('${home.path}/control.sock');
    addTearDown(client.close);
    final id = client.replay(
      method: 'GET',
      url: 'wss://127.0.0.1:${silent.port}/',
      headers: '',
      givenUp: givenUp.future,
    );
    final ended = expectLater(id, throwsA(isA<IOException>()));
    await reached.future;
    givenUp.complete();
    await ended.timeout(const Duration(seconds: 3));
    await client.status(); // which others do not mind
  }, skip: engine.existsSync() ? false : 'build bin/midhop first');

  test('a value of one answer is used by the next request', () async {
    final home = Directory('/tmp').createTempSync('midhop-ui-');
    addTearDown(() => home.deleteSync(recursive: true));
    final process = await Process.start(
      engine.absolute.path,
      ['serve', '--listen', '127.0.0.1:0', '--upstream', 'direct'],
      environment: {'MIDHOP_HOME': home.path},
    );
    addTearDown(() {
      process.kill();
      return process.exitCode; // it still cleans up in the folder
    });
    await until(() => File('${home.path}/control.sock').existsSync());

    final server = await HttpServer.bind('127.0.0.1', 0);
    addTearDown(() => server.close(force: true));
    final seen = <String?>[], cookies = <String?>[];
    server.listen((r) async {
      seen.add(r.headers.value('authorization'));
      cookies.add(r.headers.value('cookie'));
      r.response
        ..bufferOutput = false
        ..headers.contentType = ContentType.json
        ..headers.add('Set-Cookie', 'n=${cookies.length}; HttpOnly')
        ..headers.add('Set-Cookie', 'gone=1; Max-Age=0')
        ..write('{"data": [{"token"');
      await Future<void>.delayed(const Duration(milliseconds: 300));
      r.response.write(': "abc"}]}');
      await r.response.close();
    });

    final path = '${home.path}/a.http';
    File(path).writeAsStringSync(
      '@at = http://127.0.0.1:${server.port}\n\n### Login\nGET {{at}}/login\n\n'
      '> {% client.global.set("token", response.body.data[0].token) %}\n\n'
      '### Who\nGET {{at}}/me\nAuthorization: Bearer {{token}}\n',
    );
    final client = EngineClient('${home.path}/control.sock');
    addTearDown(client.close);
    Future<int> send(Saved r) async {
      final ready = await (await HttpSource.load(path)).ready(r, 'dev');
      return client.replay(method: ready.method, url: ready.url, headers: ready.headers, http1: ready.http1);
    }

    final [login, who] = (await HttpSource.load(path)).file.requests;
    await expectLater(send(who), throwsA(isA<MissingVariables>()));
    final id = await send(login);
    expect(await takeAll(client, id, login.takes, source: path, environment: 'dev'), isEmpty);
    await send(who);
    await until(() => seen.length == 2);
    expect(seen, [null, 'Bearer abc']);

    // The same as one run, where the second needs what the first brings.
    File('${home.path}/http-client.private.env.json').deleteSync();
    File(
      path,
    ).writeAsStringSync('\n### Broken\nGET {{at}}/{{none}}\n\n### Last\nGET {{at}}/me\n', mode: FileMode.append);
    final session = EngineSession(_Launcher(home.path, engine.absolute.path));
    addTearDown(session.dispose);
    await session.connect();
    final run = GroupRun(session, path);
    addTearDown(run.dispose);
    await run.start();
    expect([for (final i in run.items) i.state], [RunState.passed, RunState.passed, RunState.failed, RunState.waiting]);
    expect(run.items[2].problem, isA<MissingVariables>());
    expect(seen, [null, 'Bearer abc', null, 'Bearer abc']);
    expect(cookies, [null, null, null, 'n=3']);
    run.setStopAtFailure(false);
    run.choose(run.items[1], on: false);
    await run.start();
    expect((run.finished, run.failures, run.running), (3, 1, false));
    expect(seen.length, 6);
  }, skip: engine.existsSync() ? false : 'bin/midhop is not built');

  test(
    'list, filter, live response, refusal without trust, and a lost engine',
    () async {
      final home = Directory('/tmp').createTempSync('midhop-ui-');
      addTearDown(() => home.deleteSync(recursive: true));
      final process = await Process.start(
        engine.absolute.path,
        ['serve', '--listen', '127.0.0.1:0', '--upstream', 'direct'],
        environment: {'MIDHOP_HOME': home.path},
      );
      addTearDown(() {
        process.kill();
        return process.exitCode; // it still cleans up in the folder
      });
      await until(() => File('${home.path}/control.sock').existsSync());

      final server = await HttpServer.bind('127.0.0.1', 0);
      addTearDown(() => server.close(force: true));
      final more = Completer<void>();
      final uploads = <(String?, int, List<int>)>[];
      server.listen((r) async {
        if (r.uri.path == '/up') {
          final bytes = [for (final chunk in await r.toList()) ...chunk];
          uploads.add((r.headers.value('content-type'), r.contentLength, bytes));
        }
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

      final launcher = _Launcher(home.path, engine.absolute.path);
      final session = EngineSession(launcher);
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
      final figures = await session.client!.stats(const Filter(), StatsBy.path);
      expect((figures.total.count, figures.total.failed, figures.total.received, figures.total.timed), (3, 1, 21, 3));
      expect(
        [for (final r in figures.rows) '${r.name}${r.path}'],
        [
          for (final path in ['/a', '/b', '/bad']) '${session.groups.hosts.single.name}$path',
        ],
      );
      expect(figures.rows.first.median, greaterThan(Duration.zero));

      final host = session.groups.hosts.single.name;
      session.fold(host);
      await until(() => session.groups.levels[host]?.paths.single.name == 'bad');
      session.setFilter(Filter(host: host, path: '/a'));
      await until(() => session.total == 1 && session.groups.levels[host]!.paths.length == 3);

      // A mistake is explained, and the rows stay.
      session
        ..setFilter(const Filter())
        ..setConditions([Condition(field: FilterField.path, op: Op.matches, value: '^/(a|b')]);
      await until(() => session.filterError.contains('missing'));
      expect(session.total, isPositive);
      session.setConditions([Condition(field: FilterField.path, op: Op.matches, value: r'^/(a|b)$')]);
      await until(() => session.total == 2 && session.filterError.isEmpty);
      session.setConditions([Condition(field: FilterField.responseBody, op: Op.like, value: '{"n":?}')]);
      await until(() => session.total == 3 && !session.searching);
      session.resetFilter();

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

      final client = session.client!;
      expect(await client.devices(), isEmpty);
      final (events, messages) = await client.messages(id, offset: 1, limit: 10);
      expect((events, utf8.decode(messages.single.data)), (2, '2'));

      // Every other thing the app can ask for, against the real answers.
      final file = File('${home.path}/mock.json')..writeAsStringSync('{"mock":1}');
      final base = 'http://127.0.0.1:${server.port}';
      await client.saveRules([
        Rule(name: 'mock', url: '$base/mock', file: file.path, status: 201),
        Rule(name: 'head', kind: RuleKind.header, url: '*', response: true, field: 'X-Added', value: 'yes'),
      ]);
      expect([for (final r in await client.rules()) r.name], ['mock', 'head']);
      await expectLater(client.saveRules([Rule(url: '*', file: 'relative')]), throwsA(isA<EngineError>()));
      final photo = File('${home.path}/a b.bin')..writeAsBytesSync([for (var i = 0; i < 300000; i++) i * i >> 7 & 255]);
      final form = await HttpFile.parse('').ready(
        Saved(
          method: 'POST',
          url: '$base/up',
          headers: 'Content-Type: multipart/form-data',
          body: multipartText([const Pair('ä', '1\n2'), Pair('f', photo.path, file: true)], 'xyz'),
          files: true,
        ),
        home.path,
      );
      await client.replay(method: 'POST', url: form.url, headers: form.headers, pieces: form.pieces);
      await until(() => uploads.isNotEmpty);
      final (type, length, bytes) = uploads.single;
      expect((type, length), ('multipart/form-data; boundary=xyz', bytes.length));
      final start = utf8.encode(form.pieces.first.text), end = utf8.encode('\r\n--xyz--\r\n');
      expect(bytes.sublist(0, start.length), start);
      expect(bytes.sublist(start.length, bytes.length - end.length), photo.readAsBytesSync());
      expect(bytes.sublist(bytes.length - end.length), end);
      await expectLater(
        client.replay(method: 'POST', url: '$base/up', headers: '', pieces: [(text: '', file: '${home.path}/none')]),
        throwsA(isA<EngineError>().having((e) => e.message, 'message', contains('none'))),
      );

      final again = await client.replay(method: 'POST', url: '$base/mock', headers: 'X-A: 1', body: 'sent');
      late Detail mocked;
      await until(() => session.count >= again);
      do {
        mocked = await client.record(again);
      } while (!mocked.done);
      expect((mocked.status, mocked.rules.join(' '), mocked.request.size), (201, 'mock head', 4));
      expect(mocked.responseHeader, contains('X-Added: yes'));

      await client.saveRules([
        Rule(url: '$base/*', kind: RuleKind.pause, op: 'both'),
        Rule(url: '$base/*', kind: RuleKind.body, response: true, find: 'j(.)', regexp: true, value: r'J$1'),
      ]);
      expect((await client.rules()).last.find, 'j(.)');
      final held = await client.replay(method: 'POST', url: '$base/json', headers: 'X-A: 1', body: 'sent');
      await until(() => session.held.length == 1);
      final h = session.held.single;
      expect((h.record, h.response, h.method, h.size), (held, false, 'POST', 4));
      expect(utf8.decode(await client.heldBody(h.id)), 'sent');
      await expectLater(session.release(h.id, edit: {'method': ''}), throwsA(isA<EngineError>()));
      await session.release(h.id);
      await until(() => session.held.length == 1 && session.held.single.response);
      final answer = session.held.single;
      await session.release(answer.id, edit: {'status': 202, 'header': 'X-B: 2', 'body': 'edited'});
      await until(() => session.held.isEmpty);
      late Detail stopped;
      do {
        stopped = await client.record(held);
      } while (!stopped.done);
      expect((stopped.status, stopped.response.size, stopped.held), (202, 6, ''));
      await client.saveRules([
        Rule(
          name: 'js',
          kind: RuleKind.script,
          url: '$base/json',
          script: "function onResponse(r) { console.log(r.status); r.body = 'js' }",
        ),
      ]);
      expect((await client.rules()).single.script, contains('onResponse'));
      final scripted = await client.replay(method: 'POST', url: '$base/json', headers: 'X-A: 1', body: 'sent');
      await until(() => session.count >= scripted);
      late Detail changed;
      do {
        changed = await client.record(scripted);
      } while (!changed.done);
      expect((changed.response.size, changed.rules.join(), changed.log), (2, 'js', '200\n'));
      await expectLater(
        client.saveRules([Rule(kind: RuleKind.script, url: '*', script: 'function (')]),
        throwsA(isA<EngineError>().having((e) => e.message, 'message', contains('line 1'))),
      );
      await client.saveRules([]);

      final settings = await client.settings();
      expect(settings.upstream, 'auto', reason: 'a flag is not a setting');
      expect(settings.keepSession, isFalse, reason: 'requests hold secrets');
      await client.saveSettings(Settings(upstream: 'direct', passthrough: ['a.test'], keepSession: true));
      expect((await client.settings()).keepSession, isTrue);
      await client.saveSettings(Settings(upstream: 'direct', passthrough: ['a.test']));
      expect((await client.settings()).passthrough, ['a.test']);
      expect((await client.certificate()).trusted, isFalse);
      await client.goDirect();
      final har = File('${home.path}/out.har');
      await client.export(Filter(where: [Condition(value: 'mock')]), har);
      expect(((jsonDecode(har.readAsStringSync()) as Map)['log'] as Map)['entries'], hasLength(1));
      final (added, first, problem) = await client.import(har);
      expect((added, problem), (1, ''));
      final imported = await client.record(first);
      expect((imported.app, imported.method, imported.status), ('midhop (out.har)', 'POST', 201));
      har.writeAsStringSync('nothing ' * (4 << 20)); // refused long before its end
      await expectLater(client.import(har), throwsA(isA<EngineError>()));
      await expectLater(client.import(File('${home.path}/missing.har')), throwsA(isA<FileSystemException>()));

      // A fresh certificate is never trusted, so this must change nothing.
      await expectLater(
        session.client!.setSystemProxy(true),
        throwsA(isA<EngineError>().having((e) => e.needsTrust, 'needsTrust', isTrue)),
      );

      // The app goes on with an engine of its own, without a word.
      final before = session.client;
      process.kill(ProcessSignal.sigkill);
      await until(() => session.phase == Phase.ready && session.client != before);
      expect(session.status!.managed, isTrue);
      expect(session.status!.systemProxy, 'off');

      // That one is brought back with what it captured.
      await session.client!.replay(method: 'GET', url: '$base/kept', headers: '');
      await until(() => session.total == 1 && (session.row(0)?.done ?? false));
      final second = session.client;
      Process.killPid(launcher.started.last, ProcessSignal.sigkill);
      await until(() => session.phase == Phase.ready && session.client != second && session.total == 1);
      expect(session.row(0)!.url, '$base/kept');
      expect(launcher.started, hasLength(2));

      // Quitting ends it for good.
      await session.quit();
      final gone = EngineClient('${home.path}/control.sock');
      for (var ends = false; !ends;) {
        try {
          await gone.status();
          await Future<void>.delayed(const Duration(milliseconds: 20));
        } on IOException {
          ends = true;
        }
      }
      await Future<void>.delayed(const Duration(milliseconds: 300));
      expect(session.phase, isNot(Phase.stopped));
    },
    skip: engine.existsSync() ? false : 'bin/midhop is not built',
    timeout: const Timeout(Duration(seconds: 40)),
  );
}

class _Launcher extends EngineLauncher {
  _Launcher(String home, String engine) : super(environment: {'MIDHOP_HOME': home, 'MIDHOP_ENGINE': engine});

  /// The processes it started.
  final started = <int>[];

  @override
  Future<int> start(String engine) async {
    final pid = await super.start(engine);
    started.add(pid);
    return pid;
  }
}
