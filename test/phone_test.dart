import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/models.dart';
import 'package:tapira/engine/qr.dart';
import 'package:tapira/ui/address_menu.dart';

import 'fakes.dart';

Device device(String ip, String name, {bool proxied = false, bool https = false, String refused = ''}) =>
    Device.fromJson({'ip': ip, 'name': name, 'proxied': proxied, 'https': https, 'refused': refused});

void main() {
  test('a QR code', () {
    // This very picture was read by the detector of macOS.
    final rows = [for (final row in qrCode('http://192.168.1.5:9080/')) row.map((on) => on ? '#' : '.').join()];
    expect(rows, _code);
    expect(() => qrCode('x' * (qrMost + 1)), throwsArgumentError);
    expect(qrCode('http://255.255.255.255:65535/'), hasLength(29));
  });

  testWidgets('a phone is led from the network to HTTPS', (tester) async {
    final real = ownAddresses;
    addTearDown(() => ownAddresses = real);
    ownAddresses = () async => [('198.18.0.1', 'utun4'), ('192.168.1.5', 'en0'), ('10.0.0.9', 'en7')];
    final s = FakeSession([record(1, 200)]);
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1100, 700));
    Future<void> tick() async {
      await tester.pump(const Duration(seconds: 1));
      await tester.pump();
    }

    Finder ticks() => find.byIcon(CupertinoIcons.checkmark_circle_fill);
    await tester.tap(tip('Capture a phone'));
    await tester.pumpAndSettle();
    expect(s.fake.shares, isEmpty, reason: 'nothing is open to others before they are asked');
    expect(tester.getTopLeft(find.text('192.168.1.5')).dy, lessThan(tester.getTopLeft(find.text('198.18.0.1')).dy));
    await tester.tap(find.text('10.0.0.9'));
    await tester.pumpAndSettle();
    expect(find.text('in use'), findsOneWidget);
    await tester.tap(find.text('192.168.1.5'));
    await tester.pumpAndSettle();
    expect(s.fake.shares, ['192.168.1.5']);

    s.proxy('on', shared: '192.168.1.5:9080');
    await tick();
    expect(find.text('http://192.168.1.5:9080/'), findsOneWidget);
    expect(find.bySemanticsLabel('QR code for http://192.168.1.5:9080/'), findsOneWidget);
    expect(ticks(), findsNothing);
    expect(find.textContaining('Certificate Trust Settings'), findsOneWidget);

    s.fake.found = [device('192.168.1.23', 'Android')];
    await tick();
    expect(ticks(), findsOneWidget);
    expect(find.textContaining('Install anyway'), findsOneWidget, reason: 'it is an Android');
    s.fake.found = [device('192.168.1.23', 'Android', proxied: true, refused: 'a.test')];
    await tick();
    expect(ticks(), findsNWidgets(2));
    expect(find.textContaining('does not accept the certificate yet (a.test)'), findsOneWidget);
    s.fake.found = [device('192.168.1.23', 'Android', proxied: true, https: true, refused: 'a.test')];
    await tick();
    expect(ticks(), findsNWidgets(4));
    expect(find.textContaining('does not accept'), findsNothing);

    // One more device: the steps are about that one, even if the first goes on.
    s.fake.found = [...s.fake.found, device('192.168.1.40', 'iPhone')];
    await tick();
    expect(ticks(), findsOneWidget);
    expect(find.textContaining('Certificate Trust Settings'), findsOneWidget);
    await tester.tap(find.text('iPhone 192.168.1.40'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Android 192.168.1.23'));
    await tester.pumpAndSettle();
    expect(ticks(), findsNWidgets(4));

    await tester.tap(find.text('Stop sharing'));
    await tester.pumpAndSettle();
    expect(s.fake.shares.last, '');
    s.proxy('on');
    await tick();
    expect(find.text('Choose the network that the phone is in'), findsOneWidget);
    await tester.tap(tip('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('it fits into the smallest window in every language', (tester) async {
    for (final locale in const [
      Locale('en'),
      Locale('zh'),
      Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant'),
    ]) {
      final s = FakeSession([record(1, 200)])..proxy('on', shared: '192.168.100.100:19080');
      s.fake.found = [device('192.168.100.123', 'Android'), device('192.168.100.124', 'iPhone')];
      await pump(tester, s, locale, Brightness.dark, const Size(720, 480));
      await tester.tap(find.byIcon(CupertinoIcons.device_phone_portrait));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    }
  });
}

const _code = [
  '#######...#.##..#..##.#######',
  '#.....#.#.###.####.#..#.....#',
  '#.###.#...#.###.#.#.#.#.###.#',
  '#.###.#....#.###....#.#.###.#',
  '#.###.#.#####.#..####.#.###.#',
  '#.....#....###....##..#.....#',
  '#######.#.#.#.#.#.#.#.#######',
  '.........#...##.####.........',
  '#.#.#.#....#..##..#.....#..#.',
  '#.#....##.....##......##.#..#',
  '.######.####.#...#...####.###',
  '###.#..##...#..#...#.###.#.#.',
  '.#.#####.##.....#..#..##.#.##',
  '.##..#...##.##.###....##.##.#',
  '.#.#.####...#.###.#.#......##',
  '.#...#.####.###.###..#..##.#.',
  '#.#####...###.##..##..#....##',
  '.....#.###.##.##..#..###..#.#',
  '#.###.###...##...#...#...#.##',
  '.#..#...#..#...#...#####.#.#.',
  '#.##..#..##.#...#...#####....',
  '........#...##.###..#...#.###',
  '#######..##.#.###.###.#.##.##',
  '#.....#...#..##.#####...##.#.',
  '#.###.#.#.###.##..#.######...',
  '#.###.#...##..##..####..##...',
  '#.###.#.##.####..#.#.#..###.#',
  '#.....#..###.###...###...#.#.',
  '#######.#.#.#...#...###..#.##',
];
