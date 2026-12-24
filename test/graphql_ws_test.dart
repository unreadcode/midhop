import 'dart:convert';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:midhop/engine/models.dart';
import 'package:midhop/ui/messages.dart';
import 'package:midhop/ui/palette.dart';

import 'fakes.dart';

Message said(String text, {bool client = false, Map<String, Object>? call}) => Message.fromJson({
  'at_us': 1000,
  'op': 1,
  'client': client,
  'size': text.length,
  'data': base64.encode(utf8.encode(text)),
  'call': ?call,
});

void main() {
  testWidgets('messages of GraphQL tell what they are about', (tester) async {
    Map<String, Object> fault(bool partial, int count, List<String> errors) => {
      'kind': 'GraphQL',
      'partial': partial,
      'count': count,
      'errors': [
        for (final e in errors) {'message': e},
      ],
    };
    final s = FakeSession([record(4, 101)]);
    s.fake.talk = [
      said('{"a":0}', client: true, call: {'type': 'connection_init'}),
      said('{"a":1}', client: true, call: {'type': 'subscribe', 'id': '1', 'name': 'subscription On'}),
      said('{"a":2}', call: {'type': 'next', 'id': '0a1b2c3d-4e5f', 'name': 'query Me'}),
      said(
        '{"a":3}',
        call: {
          'type': 'next',
          'id': '1',
          'name': 'subscription On',
          'fault': fault(true, 3, ['slow']),
        },
      ),
      said(
        '{"a":4}',
        call: {
          'type': 'error',
          'id': '9',
          'fault': fault(false, 1, ['']),
        },
      ),
      said('{"type":"next"}'),
    ];
    await pump(tester, s, const Locale('en'), Brightness.light, const Size(1280, 800));
    s.select(4, open: true);
    await tester.pumpAndSettle();
    final list = find.byType(MessagesView);
    for (final text in [
      'connection_init  {"a":0}',
      'subscribe  subscription On  #1  {"a":1}',
      'next  query Me  #0a1b2c3d…  {"a":2}',
      'next  subscription On  #1  {"a":3}',
      'error  #9  {"a":4}',
      '{"type":"next"}',
    ]) {
      expect(
        find.descendant(of: list, matching: find.text(text, findRichText: true)),
        findsOneWidget,
        reason: text,
      );
    }
    final signs = find.descendant(of: list, matching: find.byIcon(CupertinoIcons.exclamationmark_circle));
    final p = Palette.of(tester.element(list));
    expect([for (final i in tester.widgetList<Icon>(signs)) i.color], [p.warning, p.danger]);
    expect(tip('Partly failed\nslow\n2 more errors'), findsOneWidget);
    expect(tip('Failed'), findsOneWidget);
  });
}
