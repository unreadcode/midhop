import 'models.dart';

/// The conditions that the filter field understands, in the order in which
/// they are offered. See engine/internal/capture/query.go.
enum Field { host, path, status, method, type, app, size, time, body, header, is_, proto, url }

extension FieldName on Field {
  String get label => this == Field.is_ ? 'is' : name;
}

/// One way to go on typing.
class Suggestion {
  const Suggestion(this.text, {this.field, this.recent = false});

  /// What the word at the cursor becomes, or the whole text if [recent].
  final String text;

  /// Set if this is only the name of a condition, which still needs a value.
  final Field? field;
  final bool recent;
}

/// Writes a condition so that the engine reads it as it was meant.
String condition(String field, String value) =>
    value.contains(RegExp(r'\s')) ? '$field:"=${value.replaceAll('"', '')}"' : '$field:=$value';

/// Where the word before the cursor starts. Quotes hold a word together.
int wordStart(String text, int cursor) {
  var start = 0, quoted = false;
  for (var i = 0; i < cursor; i++) {
    if (text[i] == '"') quoted = !quoted;
    if (!quoted && text[i].trim().isEmpty) start = i + 1;
  }
  return start;
}

/// Where the word at the cursor ends.
int wordEnd(String text, int cursor) {
  var quoted = false;
  for (var i = wordStart(text, cursor); i < text.length; i++) {
    if (text[i] == '"') quoted = !quoted;
    if (i >= cursor && !quoted && text[i].trim().isEmpty) return i;
  }
  return text.length;
}

const _values = {
  Field.status: ['2xx', '3xx', '4xx', '5xx', '>=400'],
  Field.method: ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS', 'HEAD'],
  Field.type: ['json', 'html', 'javascript', 'css', 'image', 'font', 'event-stream'],
  Field.size: ['>10k', '>100k', '>1m'],
  Field.time: ['>100ms', '>500ms', '>1s', '>5s'],
  Field.is_: ['marked', 'changed', 'error', 'running'],
  Field.proto: ['1.1', '2'],
};

/// What could follow at the cursor, best first.
List<Suggestion> suggest(String text, int cursor, {Groups groups = const Groups(), List<String> recent = const []}) {
  if (text.trim().isEmpty) {
    return [
      for (final r in recent) Suggestion(r, recent: true),
      for (final f in Field.values) Suggestion('${f.label}:', field: f),
    ];
  }
  if (cursor < 0 || cursor > text.length) return const [];
  var word = text.substring(wordStart(text, cursor), cursor);
  final not = word.startsWith('-') ? '-' : '';
  word = word.substring(not.length);
  final at = word.indexOf(':');
  if (at < 0) {
    if (word.isEmpty) return const [];
    return [
      for (final f in Field.values)
        if (f.label.startsWith(word.toLowerCase())) Suggestion('$not${f.label}:', field: f),
    ];
  }
  final name = word.substring(0, at).toLowerCase();
  final field = Field.values.where((f) => f.label == name).firstOrNull;
  if (field == null) return const [];
  final typed = word.substring(at + 1).replaceAll('"', '').replaceFirst('=', '').toLowerCase();
  if (field == Field.host || field == Field.app) {
    final found = field == Field.host ? groups.hosts : groups.apps;
    return [
      for (final g in found)
        if (g.name.toLowerCase().contains(typed) && g.name.toLowerCase() != typed)
          Suggestion('$not${condition(name, g.name)}'),
    ].take(20).toList();
  }
  return [
    for (final v in _values[field] ?? const <String>[])
      if (v.toLowerCase().startsWith(typed) && v.toLowerCase() != typed) Suggestion('$not$name:$v'),
  ];
}
