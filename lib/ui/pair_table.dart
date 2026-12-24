import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/request_parts.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'sheet.dart';
import 'window.dart';

class _Row {
  _Row(this.pair, VoidCallback changed)
    : name = TextEditingController(text: pair.name),
      value = TextEditingController(text: pair.value) {
    name.addListener(changed);
    value.addListener(changed);
  }

  Pair pair;
  final TextEditingController name, value;

  void dispose() {
    name.dispose();
    value.dispose();
  }
}

/// Names and values to edit. There is always an empty row at the end.
class PairTable extends StatefulWidget {
  const PairTable({super.key, required this.pairs, required this.onChanged, this.files = false});

  final List<Pair> pairs;
  final ValueChanged<List<Pair>> onChanged;

  /// Whether a value can also be a file.
  final bool files;

  @override
  State<PairTable> createState() => _PairTableState();
}

class _PairTableState extends State<PairTable> {
  var _rows = <_Row>[];
  final _removed = <_Row>[]; // still shown until the next frame

  @override
  void initState() {
    super.initState();
    _fill();
  }

  void _fill() {
    _removed.addAll(_rows);
    _rows = [for (final p in widget.pairs) _Row(p, _typed), _Row(const Pair('', ''), _typed)];
  }

  List<Pair> get _now => [
    for (final r in _rows)
      if (!r.pair.blank) r.pair,
  ];

  @override
  void didUpdateWidget(PairTable old) {
    super.didUpdateWidget(old);
    // What was typed here comes back as it is, and must not lose the cursor.
    final now = _now, given = [...widget.pairs.where((p) => !p.blank)];
    var same = now.length == given.length;
    for (var i = 0; same && i < now.length; i++) {
      same =
          now[i].name == given[i].name &&
          now[i].value == given[i].value &&
          now[i].on == given[i].on &&
          now[i].file == given[i].file;
    }
    if (!same) _fill();
  }

  @override
  void dispose() {
    for (final r in [..._rows, ..._removed]) {
      r.dispose();
    }
    super.dispose();
  }

  void _typed() {
    var changed = false;
    for (final r in _rows) {
      if (r.name.text == r.pair.name && r.value.text == r.pair.value) continue; // only the cursor
      r.pair = r.pair.change(name: r.name.text, value: r.value.text);
      changed = true;
    }
    if (changed) _changed();
  }

  /// Without a dialog, the path is typed.
  Future<void> _choose(_Row r) async {
    final path = hasFileDialogs ? await pickFile() : (r.pair.file ? null : r.value.text);
    if (!mounted || !_rows.contains(r) || path == null && hasFileDialogs) return;
    r.pair = r.pair.change(file: path != null, value: path);
    if (path != null) r.value.text = path;
    _changed();
  }

  void _changed() {
    if (_rows.isEmpty || !_rows.last.pair.blank) _rows.add(_Row(const Pair('', ''), _typed));
    setState(() {});
    widget.onChanged(_now);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      children: [
        for (final (i, r) in _rows.indexed)
          Padding(
            key: ObjectKey(r),
            padding: const EdgeInsets.only(bottom: 6),
            child: Opacity(
              opacity: r.pair.on ? 1 : .5,
              child: Row(
                children: [
                  SizedBox(
                    width: 26,
                    height: Sizes.control,
                    child: i == _rows.length - 1
                        ? null
                        : Tooltip(
                            message: t.sendThis,
                            child: Checkbox(
                              value: r.pair.on,
                              onChanged: (on) {
                                r.pair = r.pair.change(on: on);
                                _changed();
                              },
                            ),
                          ),
                  ),
                  const SizedBox(width: 4),
                  Expanded(
                    flex: 2,
                    child: Field(controller: r.name, hint: t.ruleName, mono: true),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    flex: 3,
                    child: Field(controller: r.value, hint: r.pair.file ? t.filePath : t.fieldValue, mono: true),
                  ),
                  if (widget.files)
                    SizedBox(
                      width: 32,
                      height: Sizes.control,
                      child: IconButton(
                        tooltip: t.chooseFile,
                        isSelected: r.pair.file,
                        icon: Icon(
                          CupertinoIcons.paperclip,
                          size: 14,
                          color: r.pair.file ? Palette.of(context).accent : Palette.of(context).faint,
                        ),
                        onPressed: () => unawaited(_choose(r)),
                      ),
                    ),
                  SizedBox(
                    width: 32,
                    height: Sizes.control,
                    child: i == _rows.length - 1
                        ? null
                        : IconButton(
                            tooltip: t.removeThis,
                            icon: Icon(CupertinoIcons.minus, size: 13, color: Palette.of(context).faint),
                            onPressed: () {
                              _removed.add(_rows.removeAt(i));
                              _changed();
                            },
                          ),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}
