import 'models.dart';

/// What a condition of the filter form looks at, in the order of the menu.
/// The names go to the engine, see engine/internal/capture/query.go.
enum FilterField {
  summary('summary'),
  url('url'),
  host('host'),
  path('path'),
  operation('operation'),
  method('method'),
  status('status', Kind.number),
  app('app'),
  type('type'),
  requestHeader('req_header'),
  responseHeader('resp_header'),
  requestBody('req_body'),
  responseBody('resp_body'),
  content('content'),
  size('size', Kind.number),
  time('time', Kind.number),
  proto('proto'),
  state('state', Kind.state);

  const FilterField(this.wire, [this.kind = Kind.text]);

  final String wire;
  final Kind kind;
}

enum Kind {
  text([
    Op.contains,
    Op.containsNot,
    Op.equals,
    Op.equalsNot,
    Op.starts,
    Op.ends,
    Op.like,
    Op.likeNot,
    Op.matches,
    Op.matchesNot,
  ]),
  number([Op.equals, Op.equalsNot, Op.greater, Op.atLeast, Op.less, Op.atMost]),
  state([Op.equals, Op.equalsNot]);

  const Kind(this.ops);

  /// How values can be compared. The first one is the default.
  final List<Op> ops;
}

enum Op {
  contains('contains'),
  containsNot('contains', not: true),
  equals('is'),
  equalsNot('is', not: true),
  starts('starts'),
  ends('ends'),
  like('like'),
  likeNot('like', not: true),
  matches('matches'),
  matchesNot('matches', not: true),
  greater('gt'),
  atLeast('ge'),
  less('lt'),
  atMost('le');

  const Op(this.wire, {this.not = false});

  final String wire;
  final bool not;
}

/// The values of [FilterField.state].
const states = ['error', 'marked', 'changed', 'running'];

/// One line of the filter form.
class Condition {
  Condition({
    this.field = FilterField.summary,
    this.op = Op.contains,
    this.value = '',
    this.matchCase = false,
    this.on = true,
  }) : id = _next++;

  const Condition._(this.id, this.field, this.op, this.value, this.matchCase, this.on);

  static int _next = 1;

  /// Tells lines apart that look the same.
  final int id;
  final FilterField field;
  final Op op;
  final String value;
  final bool matchCase;

  /// Whether the user has it switched on.
  final bool on;

  /// Whether it has an effect. Without a value it is not filled in yet.
  bool get counts => on && value.trim().isNotEmpty;

  bool get isBlank => value.isEmpty && field == FilterField.summary && op == Op.contains;

  Condition copyWith({Op? op, String? value, bool? matchCase, bool? on}) =>
      Condition._(id, field, op ?? this.op, value ?? this.value, matchCase ?? this.matchCase, on ?? this.on);

  /// Looks at something else. What was chosen stays as far as it makes sense.
  Condition about(FilterField to) => Condition._(
    id,
    to,
    to.kind.ops.contains(op) ? op : to.kind.ops.first,
    to.kind == field.kind
        ? value
        : to.kind == Kind.state
        ? states.first
        : '',
    matchCase,
    on,
  );

  Map<String, Object> toJson() => {
    'field': field.wire,
    'op': op.wire,
    'not': op.not,
    // Spaces at the ends of a text may be meant.
    'value': field.kind == Kind.text ? value : value.trim(),
    'case': matchCase && field.kind == Kind.text,
  };

  /// Equal conditions let the same requests through.
  @override
  bool operator ==(Object other) =>
      other is Condition &&
      (other.field, other.op, other.value, other.matchCase, other.on) == (field, op, value, matchCase, on);

  @override
  int get hashCode => Object.hash(field, op, value, matchCase, on);
}

const _common = {
  FilterField.status: ['2xx', '3xx', '4xx', '5xx'],
  FilterField.method: ['GET', 'POST', 'PUT', 'PATCH', 'DELETE', 'OPTIONS', 'HEAD'],
  FilterField.type: ['json', 'html', 'javascript', 'css', 'image', 'font', 'event-stream'],
  FilterField.size: ['10k', '100k', '1m'],
  FilterField.time: ['100ms', '500ms', '1s', '5s'],
  FilterField.proto: ['HTTP/1.1', 'HTTP/2.0'],
};

/// Values that could be meant by what was typed so far.
List<String> suggest(
  FilterField field,
  String typed, {
  Groups groups = const Groups(),
  List<String> recent = const [],
}) {
  final text = typed.trim().toLowerCase();
  final all = switch (field) {
    FilterField.host => [for (final g in groups.hosts) g.name],
    FilterField.app => [for (final g in groups.apps) g.name],
    _ => _common[field] ?? recent,
  };
  return [
    for (final v in all)
      if (v.toLowerCase().contains(text) && v.toLowerCase() != text) v,
  ].take(50).toList();
}
