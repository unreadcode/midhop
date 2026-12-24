import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:tapira/engine/http_file.dart';
import 'package:tapira/engine/library.dart';

void main() {
  late Directory home;
  late Library lib;
  setUp(() {
    home = Directory.systemTemp.createTempSync('tapira');
    lib = Library('${home.path}/favorites.http', () => ['${home.path}/other/shop.http']);
  });
  tearDown(() => home.deleteSync(recursive: true));
  List<String> names() => [for (final g in lib.groups) Library.nameOf(g.path)];

  test('a request takes along all that was written for it', () async {
    final own = File('${home.path}/favorites.http')
      ..writeAsStringSync(
        '@host = https://a.test\n\n### one\nGET https://a.test/1\n\n'
        '### two\n// why it is here\n# @name second\n@late = 7\n< {% request.variables.set("a", "b") %}\n'
        'GET https://a.test/2 HTTP/2\n# X-Debug: 1\nAccept: */*\n\n> {% client.test("mine", function() {}) %}\n\n'
        '### three\nGET https://a.test/3\n',
      );
    await lib.load();
    final to = await lib.addGroup('Mine', '### first\r\nGET https://a.test/0\r\n');
    final from = lib.at(own.path);
    await lib.move(from, from.file.requests[1], to);
    expect(
      own.readAsStringSync(),
      '@host = https://a.test\n\n### one\nGET https://a.test/1\n\n###\n@late = 7\n\n### three\nGET https://a.test/3\n',
    );
    expect(
      File(to).readAsStringSync().replaceAll('\r\n', '\n').trimRight(),
      '### first\nGET https://a.test/0\n\n'
      '### two\n// why it is here\n# @name second\n< {% request.variables.set("a", "b") %}\n'
      'GET https://a.test/2 HTTP/2\n# X-Debug: 1\nAccept: */*\n\n> {% client.test("mine", function() {}) %}',
    );
    expect(File(to).readAsStringSync().replaceAll('\r\n', ''), isNot(contains('\n')));
  });

  test('groups are files next to the one for the rest', () async {
    await lib.load();
    expect(names(), ['shop']);
    expect(lib.groups.single.error, isNotEmpty);
    await lib.addGroup('Users');
    await lib.addGroup('订单');
    for (final name in ['a/b: c?', '..', '.x', 'con', 'favorites', '100%', '%2f', 'end.']) {
      final path = await lib.addGroup(name);
      expect(File(path).parent.path, home.path, reason: name);
      expect(Library.nameOf(path), name);
    }
    expect(names(), containsAll(['Users', '订单', 'a/b: c?', 'shop']));
    await expectLater(lib.addGroup(' Users '), throwsA(isA<GroupExists>()));
    expect(File('${home.path}/favorites.http').existsSync(), isFalse);
  });

  test('a group is renamed and removed with its requests', () async {
    final path = await lib.addGroup('a');
    await lib
        .at(path)
        .change(
          to: const Saved(name: 'x', url: 'https://a.test/'),
        );
    await lib.addGroup('b');
    await expectLater(lib.renameGroup(path, 'b'), throwsA(isA<GroupExists>()));
    final now = await lib.renameGroup(path, 'A');
    expect(lib.at(now).file.requests.single.name, 'x');
    expect(names(), ['A', 'b', 'shop']);
    await lib.removeGroup(now);
    expect(names(), ['b', 'shop']);
    expect(() => lib.removeGroup('${home.path}/other/shop.http'), throwsArgumentError);
    expect(() => lib.removeGroup(lib.own), throwsArgumentError);
  });

  test('a request moves with its variables to take', () async {
    final a = await lib.addGroup('a');
    File(lib.own).writeAsStringSync(
      '### one\nGET https://a.test/1\n\n> {%\n    client.global.set("n", response.body.count);\n%}\n\n### two\nGET https://a.test/2\n',
    );
    await lib.load();
    await lib.move(lib.loose!, lib.loose!.file.requests.first, a);
    await lib.load();
    expect(lib.loose!.file.requests.single.name, 'two');
    expect(lib.at(a).file.requests.single.takes.single.name, 'n');
  });
}
