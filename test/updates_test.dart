import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/client.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/engine/prefs.dart';
import 'package:midhop/engine/updates.dart';
import 'package:midhop/l10n/app_localizations.dart';
import 'package:midhop/ui/palette.dart';
import 'package:midhop/ui/settings.dart';
import 'package:midhop/ui/toolbar.dart';

import 'fakes.dart';

const _release = Release('0.2.0', 'https://github.com/unreadcode/midhop/releases/tag/v0.2.0');

void main() {
  test('asks once a day, and sooner after a failure', () async {
    var now = DateTime(2026, 12, 25), asked = 0;
    Object? problem = EngineError(502, 'no network');
    final updates = Updates(Prefs('/none/ui.json'), () async {
      asked++;
      if (problem case final p?) throw p;
      return _release;
    }, now: () => now);
    await updates.check();
    expect((asked, updates.newer), (1, null));
    problem = const SocketException('gone');
    await updates.check();
    problem = null;
    await updates.check();
    expect((asked, updates.newer), (3, _release));

    for (var hour = 1; hour < 24; hour++) {
      now = now.add(const Duration(hours: 1));
      await updates.check();
    }
    expect(asked, 3);
    now = now.add(const Duration(minutes: 59)); // timers are not exact
    await updates.check();
    expect(asked, 4);
    updates.dispose();
  });

  test('does not ask if the user does not want it, also after a start', () async {
    final dir = Directory.systemTemp.createTempSync('midhop');
    addTearDown(() => dir.deleteSync(recursive: true));
    final prefs = Prefs('${dir.path}/ui.json');
    var asked = 0;
    Future<Release?> ask() async {
      asked++;
      return _release;
    }

    final updates = Updates(prefs, ask);
    expect(updates.on, isTrue);
    await updates.check();
    expect(updates.newer, _release);
    updates.turn(false);
    expect(updates.newer, isNull);
    await updates.check();
    expect(asked, 1);
    prefs.saveNow();

    final next = Updates(Prefs('${dir.path}/ui.json'), ask);
    await next.check();
    expect((next.on, asked), (false, 1));
    next.turn(true);
    await pumpEventQueue();
    expect((next.newer, asked), (_release, 2));
    updates.dispose();
    next.dispose();
  });

  test('an answer that comes too late does no harm', () async {
    late final Updates updates;
    updates = Updates(Prefs('/none/ui.json'), () async {
      updates.dispose();
      return _release;
    });
    await updates.check();
    expect(updates.newer, isNull);
  });

  Future<FakeSession> pump(WidgetTester tester, Widget Function(FakeSession s) child) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1000, 700);
    addTearDown(tester.view.reset);
    final s = FakeSession([record(1, 200)]);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child(s)),
      ),
    );
    await tester.pumpAndSettle();
    return s;
  }

  testWidgets('the toolbar leads to the page of a newer release', (tester) async {
    final opened = <String>[];
    var works = true;
    final s = await pump(
      tester,
      (s) => Toolbar(
        session: s,
        open: (url) async {
          opened.add(url);
          return works;
        },
      ),
    );
    final said = <String>[];
    s.said.listen(said.add);
    await s.updates.check();
    await tester.pump();
    expect(find.text('0.2.0'), findsNothing);

    s.fake.newest = _release;
    s.updates
      ..turn(false)
      ..turn(true);
    await tester.pumpAndSettle();
    await tester.tap(find.text('0.2.0'));
    await tester.pumpAndSettle();
    expect(opened, [_release.page]);
    expect(said, isEmpty);

    works = false;
    await tester.tap(find.text('0.2.0'));
    await tester.pumpAndSettle();
    expect(said, [_release.page]);

    s.updates.turn(false);
    await tester.pumpAndSettle();
    expect(find.text('0.2.0'), findsNothing);
    s.prefs.saveNow();
  });

  testWidgets('the settings tell the version and turn the check off', (tester) async {
    final s = await pump(
      tester,
      (s) => Builder(
        builder: (context) => TextButton(onPressed: () => showSettings(context, s), child: const Text('open')),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    expect(find.textContaining('You have version 0.1.0.'), findsOneWidget);
    await tester.ensureVisible(find.text('Do not check'));
    await tester.tap(find.text('Do not check'));
    await tester.pumpAndSettle();
    expect(s.updates.on, isFalse);
    await tester.tap(find.text('Tell me'));
    await tester.pumpAndSettle();
    expect(s.updates.on, isTrue);
    s.prefs.saveNow();
  });
}
