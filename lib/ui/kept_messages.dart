import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/foundation.dart' show listEquals;
import 'package:flutter/material.dart';

import '../engine/kept_messages.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'sheet.dart';

/// A [KeptMessage] while it is edited.
class MessageField {
  MessageField(KeptMessage m, VoidCallback changed)
    : _mark = m.mark,
      text = TextEditingController(text: m.text)..addListener(changed);

  final String _mark;
  final TextEditingController text;

  KeptMessage get value => KeptMessage(messageText(text.text), _mark);
}

/// The messages of a request while it is edited.
class MessageRows {
  MessageRows(this._changed);

  final VoidCallback _changed;
  final rows = <MessageField>[];
  final _removed = <MessageField>[]; // still shown until the next frame
  String _body = '';

  /// Shows what is in [body], or what was typed since.
  void load(String body, [List<KeptMessage>? typed]) {
    _removed.addAll(rows);
    _body = body;
    rows
      ..clear()
      ..addAll([for (final m in typed ?? messagesIn(body)) MessageField(m, _changed)]);
  }

  /// As they are in the fields.
  List<KeptMessage> get typed => [
    for (final r in rows)
      if (!r.value.blank) KeptMessage(r.text.text, r._mark),
  ];

  List<KeptMessage> get _values => [
    for (final r in rows)
      if (!r.value.blank) r.value,
  ];

  /// Whether a line in a message would end it in the file.
  bool get misread => !listEquals(messagesIn(bodyOfMessages(_values)), _values);

  /// As it was read, as long as the messages are the same.
  String get body {
    final now = _values;
    return listEquals(now, messagesIn(_body)) ? _body : bodyOfMessages(now);
  }

  /// Adds a message, unless it is there already.
  void add([String text = '']) {
    final m = messageText(text);
    if (m.isNotEmpty && rows.any((r) => r.value.text == m)) return;
    rows.add(MessageField(KeptMessage(text), _changed));
    _changed();
  }

  void remove(MessageField row) {
    rows.remove(row);
    _removed.add(row);
    _changed();
  }

  void dispose() {
    for (final r in [...rows, ..._removed]) {
      r.text.dispose();
    }
  }
}

class KeptMessagesView extends StatelessWidget {
  const KeptMessagesView({super.key, required this.rows, required this.onSend});

  final MessageRows rows;

  /// Sends one, if there is a connection.
  final ValueChanged<String>? onSend;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), send = onSend;
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      children: [
        for (final row in rows.rows)
          Padding(
            key: ObjectKey(row),
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: row.text,
                    minLines: 1,
                    maxLines: 6,
                    style: Type.mono,
                    decoration: fieldDecoration(p, hint: t.messageHint, mono: true),
                  ),
                ),
                const SizedBox(width: 4),
                IconButton(
                  tooltip: t.send,
                  icon: const Icon(CupertinoIcons.paperplane, size: 14),
                  onPressed: send == null || row.value.text.isEmpty ? null : () => send(row.text.text),
                ),
                IconButton(
                  tooltip: t.removeThis,
                  icon: const Icon(CupertinoIcons.minus, size: 13),
                  onPressed: () => rows.remove(row),
                ),
              ],
            ),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(onPressed: rows.add, child: Text(t.addMessage)),
        ),
      ],
    );
  }
}
