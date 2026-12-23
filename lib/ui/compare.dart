import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/diff.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';

/// One of two requests to compare, as lines of text.
class Side {
  Side(this.detail, this.request, this.response);

  final Detail detail;
  final BodyData request, response;

  /// Only the start of some content is here.
  bool get cut =>
      [detail.request, detail.response].any((b) => b.truncated.isNotEmpty) ||
      [request, response].any((b) => b.bytes.length >= editLimit);

  static Future<Side> load(EngineClient client, int id) async {
    Future<BodyData> body(bool response) async {
      try {
        return await client.body(id, response: response, limit: editLimit);
      } on EngineError catch (e) {
        return BodyData(Uint8List(0), '', problem: e.message);
      }
    }

    return Side(await client.record(id), await body(false), await body(true));
  }
}

/// The parts that are compared, each as lines.
typedef _Parts = List<List<String>>;

class _Input {
  _Input(Side s)
    : url = s.detail.url,
      method = s.detail.method,
      status = s.detail.status,
      requestHeader = s.detail.requestHeader,
      responseHeader = s.detail.responseHeader,
      request = s.request.bytes,
      response = s.response.bytes,
      requestNote = s.request.problem,
      responseNote = s.response.problem;
  final String url, method, requestHeader, responseHeader, requestNote, responseNote;
  final int status;
  final Uint8List request, response;
}

_Parts _parts(_Input i) {
  // Parameters are easier to compare one by one, headers in a fixed order.
  final at = i.url.indexOf('?');
  List<String> headers(String block) => [
    for (final h in parseHeaders(block))
      if (!h.$1.startsWith(':')) '${h.$1.toLowerCase()}: ${h.$2}',
  ]..sort();
  List<String> body(Uint8List bytes, String note) {
    if (note.isNotEmpty) return [note];
    if (bytes.isEmpty) return const [];
    if (looksBinary(bytes)) return [for (var i = 0; i * 16 < bytes.length; i++) hexLine(bytes, i)];
    final text = decodeText(bytes);
    return (indentJson(text) ?? text).split('\n');
  }

  return [
    body(i.response, i.responseNote),
    ['${i.status}', ...headers(i.responseHeader)],
    [
      '${i.method} ${at < 0 ? i.url : i.url.substring(0, at)}',
      if (at >= 0)
        for (final p in i.url.substring(at + 1).split('&')) '  $p',
      ...body(i.request, i.requestNote),
    ],
    headers(i.requestHeader),
  ];
}

class _Part {
  _Part(this.left, this.right) : rows = diffLines(left, right);
  final List<String> left, right;
  final List<DiffRow> rows;
  late final int changes = rows.where((r) => !r.same).length;
}

List<_Part> _compare((_Input, _Input) sides) {
  final a = _parts(sides.$1), b = _parts(sides.$2);
  return [for (var i = 0; i < a.length; i++) _Part(a[i], b[i])];
}

Future<void> showCompare(BuildContext context, Side a, Side b) async {
  final parts = await compute(_compare, (_Input(a), _Input(b)));
  if (!context.mounted) return;
  await showDialog<void>(
    context: context,
    builder: (_) => _Compare(a: a.detail, b: b.detail, parts: parts, cut: a.cut || b.cut),
  );
}

class _Compare extends StatefulWidget {
  const _Compare({required this.a, required this.b, required this.parts, required this.cut});

  final Detail a, b;
  final List<_Part> parts;
  final bool cut;

  @override
  State<_Compare> createState() => _CompareState();
}

/// A row to show, or a run of equal ones that is left out.
typedef _Shown = ({int row, int hidden});

class _CompareState extends State<_Compare> {
  /// How many equal lines stay visible around a change.
  static const _around = 3;

  late int _tab = widget.parts.indexWhere((p) => p.changes > 0).clamp(0, 3);
  final _open = <(int, int)>{}; // runs that the user asked to see
  List<_Shown> _shown = const [];

  @override
  void initState() {
    super.initState();
    _arrange();
  }

  void _arrange() {
    final rows = widget.parts[_tab].rows, out = <_Shown>[];
    for (var i = 0; i < rows.length;) {
      var end = i;
      while (end < rows.length && rows[end].same) {
        end++;
      }
      final from = i == 0 ? 0 : i + _around, to = end == rows.length ? end : end - _around;
      if (to - from > 2 && !_open.contains((_tab, from))) {
        for (; i < from; i++) {
          out.add((row: i, hidden: 0));
        }
        out.add((row: from, hidden: to - from));
        i = to;
      }
      for (; i < end; i++) {
        out.add((row: i, hidden: 0));
      }
      for (; i < rows.length && !rows[i].same; i++) {
        out.add((row: i, hidden: 0));
      }
    }
    _shown = out;
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), part = widget.parts[_tab];
    final names = [t.response, t.responseHeaders, t.request, t.requestHeaders];
    Widget title(Detail d) => Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12),
        child: Text(
          '#${d.id}  ${d.status > 0 ? '${d.status}  ' : ''}${d.method}  ${d.url}',
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Type.small.copyWith(color: p.faint),
        ),
      ),
    );
    return Sheet(
      title: t.compare,
      width: 1200,
      height: 800,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: Segments(
                options: [
                  for (final (i, name) in names.indexed)
                    (i, widget.parts[i].changes == 0 ? name : '$name (${widget.parts[i].changes})'),
                ],
                selected: _tab,
                onSelect: (i) => setState(() {
                  _tab = i;
                  _arrange();
                }),
              ),
            ),
          ),
          Container(
            padding: const EdgeInsets.symmetric(vertical: 6),
            decoration: BoxDecoration(
              border: Border.symmetric(horizontal: BorderSide(color: p.line)),
            ),
            child: Row(children: [title(widget.a), title(widget.b)]),
          ),
          if (widget.cut)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 6, 20, 6),
              child: Text(t.compareCut, style: Type.small.copyWith(color: p.warning)),
            ),
          Expanded(
            child: part.changes == 0
                ? Center(
                    child: Text(t.noDifference, style: TextStyle(color: p.faint)),
                  )
                : SelectionArea(
                    child: ListView.builder(
                      key: ValueKey(_tab),
                      itemCount: _shown.length,
                      itemBuilder: (context, i) => _row(p, t, part, _shown[i]),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Widget _row(Palette p, AppLocalizations t, _Part part, _Shown shown) {
    if (shown.hidden > 0) {
      return SelectionContainer.disabled(
        child: Material(
          color: p.chrome,
          child: InkWell(
            onTap: () => setState(() {
              _open.add((_tab, shown.row));
              _arrange();
            }),
            child: SizedBox(
              height: Sizes.control,
              child: Center(
                child: Text(t.sameLines(shown.hidden), style: Type.small.copyWith(color: p.faint)),
              ),
            ),
          ),
        ),
      );
    }
    final row = part.rows[shown.row];
    final left = row.left == null ? null : part.left[row.left!],
        right = row.right == null ? null : part.right[row.right!];
    final (head, tail) = row.same || left == null || right == null ? (0, 0) : sharedEnds(left, right);
    Widget side(String? text, int? number, Color changed, Color word) => Expanded(
      child: Container(
        color: row.same
            ? null
            : text == null
            ? p.chrome
            : changed,
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SelectionContainer.disabled(
              child: SizedBox(
                width: 44,
                child: Text(
                  number == null ? '' : '${number + 1}',
                  textAlign: TextAlign.right,
                  style: Type.mono.copyWith(color: p.faint),
                ),
              ),
            ),
            const SizedBox(width: 10),
            Expanded(child: _text(p, text ?? '', row.same ? null : (head, tail), word)),
          ],
        ),
      ),
    );
    return IntrinsicHeight(
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          side(left, row.left, p.removed, p.removedWord),
          Container(width: 1, color: p.line),
          side(right, row.right, p.added, p.addedWord),
        ],
      ),
    );
  }

  /// Longer lines are cut: laying them out takes too long.
  static const _longest = 4000;

  Widget _text(Palette p, String text, (int, int)? shared, Color word) {
    if (text.length > _longest) {
      // Shows the part around the first difference.
      final (head, tail) = shared ?? (0, 0);
      final from = max(0, min(head - 200, text.length - _longest)), to = from + _longest;
      final before = from > 0 ? '…' : '', after = to < text.length ? '…' : '';
      final end = min(max(text.length - tail, head), to);
      text = '$before${text.substring(from, to)}$after';
      if (shared != null) {
        final start = head - from + before.length;
        shared = (start, text.length - max(start, end - from + before.length));
      }
    }
    if (shared == null || shared == (0, 0)) return Text(text, style: Type.mono);
    final (head, tail) = shared;
    return Text.rich(
      TextSpan(
        style: Type.mono,
        children: [
          TextSpan(text: text.substring(0, head)),
          TextSpan(
            text: text.substring(head, text.length - tail),
            style: TextStyle(backgroundColor: word),
          ),
          TextSpan(text: text.substring(text.length - tail)),
        ],
      ),
    );
  }
}
