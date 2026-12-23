import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart' hide Page;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/main.dart';
import 'package:tapira/ui/app_icon.dart';
import 'package:tapira/ui/palette.dart';

import 'fakes.dart';

/// One transparent pixel.
final _png = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg==',
);

class _Session extends FakeSession {
  _Session(super.rows);

  @override
  Future<void> connect() async {}
}

void main() {
  const channel = MethodChannel('tapira/window');
  final calls = <MethodCall>[];
  setUp(() {
    calls.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, (c) async {
      calls.add(c);
      return c.method == 'icon' && c.arguments == '/A.app' ? _png : null;
    });
  });

  testWidgets('the app is dark until the user chooses otherwise', (tester) async {
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final s = _Session([record(1, 200)]);
    await tester.pumpWidget(TapiraApp(session: s));
    await tester.pumpAndSettle();
    Brightness now() => Theme.of(tester.element(find.byType(Scaffold))).brightness;
    expect(now(), Brightness.dark);

    await tester.tap(tip('Settings').first);
    await tester.pumpAndSettle();
    for (final (label, name, brightness) in [
      ('Light', 'light', Brightness.light),
      ('Dark', 'dark', Brightness.dark),
      ('System', 'system', Brightness.light),
    ]) {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
      expect(now(), brightness);
      expect(calls.lastWhere((c) => c.method == 'appearance').arguments, name);
    }
    s.prefs.saveNow();
  });

  testWidgets('programs show their icon, or that of an executable', (tester) async {
    Future<void> show(String path) => tester.pumpWidget(
      MaterialApp(
        theme: buildTheme(Brightness.dark),
        home: Row(children: [AppIcon(path), AppIcon(path)]),
      ),
    );
    for (final (path, images) in [('/A.app', 2), ('/usr/bin/tool', 0), ('', 0), ('/A.app', 2)]) {
      await show(path);
      await tester.pumpAndSettle();
      expect(find.byType(Image), findsNWidgets(images), reason: path);
    }
    // Each program is asked for once.
    expect([for (final c in calls) c.arguments], ['/A.app', '/usr/bin/tool']);
  });

  test('text can be read on every surface', () {
    double light(Color c) => c.computeLuminance();
    double contrast(Color a, Color b) => (max(light(a), light(b)) + .05) / (min(light(a), light(b)) + .05);
    for (final p in [Palette.light, Palette.dark]) {
      for (final text in [
        p.ink,
        p.faint,
        p.accent,
        p.success,
        p.warning,
        p.danger,
        p.codeName,
        p.codeText,
        p.codeValue,
      ]) {
        for (final on in [p.chrome, p.band, p.sheet, p.field]) {
          expect(contrast(text, on), greaterThanOrEqualTo(4.5), reason: '$text on $on');
        }
      }
      for (final (text, on) in [
        (p.onSelection, p.selection),
        (p.faintOnSelection, p.selection),
        (p.ink, p.raised),
        (p.onAccent, p.accent),
        (p.hint, p.sheet),
        for (final (ground, text) in [...p.methods.values, p.otherMethod]) (text, ground),
        for (final c in [p.success, p.warning, p.danger]) (c, tinted(p, c)),
        // Methods and versions in the raw text.
        for (final (_, text) in [...p.methods.values, p.otherMethod]) (text, p.sheet),
      ]) {
        expect(contrast(text, on), greaterThanOrEqualTo(4.5), reason: '$text on $on');
      }
      for (final on in [p.found, p.removed, p.removedWord, p.added, p.addedWord]) {
        expect(contrast(p.ink, on), greaterThanOrEqualTo(4.5), reason: '$on');
      }
    }
  });
}
