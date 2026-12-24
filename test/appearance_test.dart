import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/material.dart' hide Page;
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/prefs.dart';
import 'package:midhop/main.dart';
import 'package:midhop/ui/app_icon.dart';
import 'package:midhop/ui/palette.dart';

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
  const channel = MethodChannel('midhop/window');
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
    await tester.pumpWidget(MidhopApp(session: s));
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

  testWidgets('the user chooses the colour of the theme', (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(1280, 800);
    addTearDown(tester.view.reset);
    final s = _Session([record(1, 200)]);
    await tester.pumpWidget(MidhopApp(session: s));
    await tester.pumpAndSettle();
    Palette now() => Palette.of(tester.element(find.byType(Scaffold)));
    expect(now(), Palette.dark);

    await tester.tap(tip('Settings').first);
    await tester.pumpAndSettle();
    for (final (name, theme) in [
      ('Cyan', 'cyan'),
      ('Blue', 'blue'),
      ('Purple', 'purple'),
      ('Pink', 'pink'),
      ('Green', 'green'),
    ]) {
      expect(find.text(name), findsNothing);
      await tester.tap(find.bySemanticsLabel(name));
      await tester.pumpAndSettle();
      expect(s.prefs.theme.value, theme);
      expect(now(), Palette.themes[theme]!.$2);
      expect(find.text(name), findsOneWidget);
      expect(tester.getSemantics(find.bySemanticsLabel(name)), isSemantics(isButton: true, isSelected: true));
    }
    // Each has a light side, too.
    await tester.tap(find.bySemanticsLabel('Blue'));
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(now(), Palette.themes['blue']!.$1);
    s.prefs.saveNow();
    semantics.dispose();
  });

  test('the theme is kept, and an unknown one ignored', () {
    final dir = Directory.systemTemp.createTempSync('midhop');
    addTearDown(() => dir.deleteSync(recursive: true));
    final path = '${dir.path}/ui.json';
    Prefs(path)
      ..theme.value = 'purple'
      ..save()
      ..saveNow();
    expect(Prefs(path).theme.value, 'purple');
    File(path).writeAsStringSync('{"theme": "beige", "sidebar": 300}');
    expect(Prefs(path).theme.value, 'green');
    expect(Prefs(path).sidebar, 300);
    expect(Palette.themes.keys, Prefs.themes);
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
    for (final p in [
      for (final (light, dark) in Palette.themes.values) ...[light, dark],
    ]) {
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
