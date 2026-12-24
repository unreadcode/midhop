/// A message that is kept with the request of a WebSocket.
class KeptMessage {
  const KeptMessage(this.text, [this.mark = '']);

  final String text;

  /// What other editors read behind the "===" above it.
  final String mark;

  bool get blank => text.isEmpty && mark.isEmpty;

  @override
  bool operator ==(Object other) => other is KeptMessage && other.text == text && other.mark == mark;

  @override
  int get hashCode => Object.hash(text, mark);
}

final _line = RegExp(r'^===(\s.*)?$');

/// A message without the empty lines around it, which a file has for looks, and
/// with the line ends of the file.
String messageText(String typed) => typed.trim().isEmpty
    ? ''
    : typed
          .replaceAll(RegExp(r'\r+(?=\n|$)'), '')
          .replaceFirst(RegExp(r'^(?:[^\S\n]*\n)+'), '')
          .replaceFirst(RegExp(r'(?:\n[^\S\n]*)+$'), '');

/// The messages in the body of a request, where the JetBrains editors keep
/// them: each below a line of "===".
List<KeptMessage> messagesIn(String body) {
  final out = <KeptMessage>[], lines = <String>[];
  var mark = '';
  void end() {
    final m = KeptMessage(messageText(lines.join('\n')), mark);
    if (!m.blank) out.add(m);
    lines.clear();
  }

  // A file whose lines do not all end alike leaves the odd ones their end.
  for (final line in body.split('\n')) {
    final l = line.endsWith('\r') ? line.substring(0, line.length - 1) : line;
    if (_line.firstMatch(l) case final m?) {
      end();
      mark = (m[1] ?? '').trim();
    } else {
      lines.add(l);
    }
  }
  end();
  return out;
}

/// The opposite of [messagesIn].
String bodyOfMessages(List<KeptMessage> messages) => [
  for (final m in messages) ...['===${m.mark.isEmpty ? '' : ' ${m.mark}'}', if (m.text.isNotEmpty) m.text],
].join('\n');
