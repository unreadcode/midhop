import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/ui/actions.dart';

import 'fakes.dart';

void main() {
  const channel = MethodChannel('tapira/window');

  testWidgets('a HAR file is opened', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    String? path = '/x/my.har';
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (c) async => c.method == 'pickFile' ? path : null,
    );
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.dark, const Size(960, 480));
    expect(tip('Open a HAR file  ⌘O'), findsOneWidget);

    await tester.tap(tip('Open a HAR file  ⌘O'));
    await tester.pumpAndSettle();
    expect(s.fake.imported, ['/x/my.har']);
    expect(find.text('2 requests added'), findsOneWidget);

    path = '/x/bad.har';
    await tester.sendKeyDownEvent(LogicalKeyboardKey.metaLeft);
    await tester.sendKeyEvent(LogicalKeyboardKey.keyO);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.metaLeft);
    await tester.pumpAndSettle();
    expect(find.text('The file cannot be opened: this is not a HAR file'), findsOneWidget);

    path = null; // cancelled
    await RequestActions(tester.element(find.byType(Scaffold).first), s).import();
    expect(s.fake.imported, hasLength(2));
    await tester.pumpWidget(const SizedBox());
    s.prefs.saveNow();
    debugDefaultTargetPlatformOverride = null;
  });
}
