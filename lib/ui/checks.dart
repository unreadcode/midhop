import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/check.dart';
import '../engine/client.dart';
import '../engine/models.dart';
import '../l10n/app_localizations.dart';
import 'choice.dart';
import 'palette.dart';
import 'sheet.dart';

String _placeName(AppLocalizations t, CheckOf of) => switch (of) {
  CheckOf.status => t.fieldStatus,
  CheckOf.header => t.checkHeader,
  CheckOf.json => 'JSON',
};

String _wayName(AppLocalizations t, CheckHow how) => switch (how) {
  CheckHow.equal => t.opEquals,
  CheckHow.below => t.opLess,
  CheckHow.contains => t.opContains,
  CheckHow.exists => t.checkExists,
};

/// What was there instead, or why there is nothing.
String _foundText(AppLocalizations t, Checked c) => switch (c.lack) {
  Lack.missing => t.checkMissing,
  Lack.notSimple => '${t.checkNotSimple}: ${c.found}',
  Lack.notText => t.notText,
  Lack.notJson => t.notJson,
  Lack.cut => t.checkCut,
  Lack.unreadable => c.problem,
  null => c.found.isEmpty ? '""' : c.found,
};

/// A check that does not hold, in one line.
String checkedText(AppLocalizations t, Checked c) {
  final check = c.check;
  final wanted = [
    if (check.of == CheckOf.status) t.fieldStatus else check.at,
    _wayName(t, check.how),
    if (check.how != CheckHow.exists) check.value.isEmpty ? '""' : inLine(check.value),
  ].join(' ');
  return t.checkBroken(wanted, _foundText(t, c));
}

/// Why a check cannot be kept.
String badCheckText(AppLocalizations t, Check c) => switch (c.of) {
  CheckOf.status => t.badStatus(c.value),
  _ when c.validPlace => t.checkNoText(c.at),
  CheckOf.header => t.badHeaderName(c.at),
  CheckOf.json => t.badTake(c.at),
};

/// The fields of a [Check].
class CheckFields {
  CheckFields(Check c, VoidCallback changed)
    : _of = c.of,
      _how = c.how,
      at = TextEditingController(text: c.at)..addListener(changed),
      text = TextEditingController(text: c.value)..addListener(changed),
      _changed = changed;

  final TextEditingController at, text;
  final VoidCallback _changed;
  CheckOf _of;
  CheckHow _how;

  CheckOf get of => _of;
  set of(CheckOf v) {
    if (v == _of) return;
    // A status is of no use for the others.
    final other = v == CheckOf.status || _of == CheckOf.status;
    _of = v;
    if (other || !v.ways.contains(_how)) _how = v.ways.first;
    if (other) text.text = v == CheckOf.status ? '200' : '';
    _changed();
  }

  CheckHow get how => _how;
  set how(CheckHow v) {
    _how = v;
    _changed();
  }

  /// The spaces around a value may matter, those around a name cannot.
  Check get value => Check(_of, at.text.trim(), _how, _of == CheckOf.status ? text.text.trim() : text.text);
  bool get blank => text.text.trim().isEmpty && (_of == CheckOf.status || at.text.trim().isEmpty);

  void dispose() {
    at.dispose();
    text.dispose();
  }
}

/// The checks of a request while it is edited, and how they came out.
class CheckRows {
  CheckRows(List<Check> checks, this._changed) {
    rows = [for (final c in checks) CheckFields(c, _changed)];
  }

  final VoidCallback _changed;
  late final List<CheckFields> rows;
  final _removed = <CheckFields>[]; // still shown until the next frame
  bool _gone = false;

  EngineClient? _client; // another one starts over with the numbers
  int? _record;
  List<Check> _asked = const [];
  List<Checked> _results = const [];

  List<Check> get values => [
    for (final r in rows)
      if (!r.blank) r.value,
  ];

  void add() {
    rows.add(CheckFields(const Check.status(CheckHow.equal, '200'), _changed));
    _changed();
  }

  void remove(CheckFields row) {
    rows.remove(row);
    _removed.add(row);
    _changed();
  }

  /// The request was sent as the record [id].
  void sent(EngineClient client, int id, List<Check> checks) {
    _client = client;
    _record = id;
    _asked = checks;
    _results = const [];
  }

  /// Compares the answer once it is complete.
  Future<void> compare(EngineClient client, Detail d) async {
    if (!d.done || client != _client || d.id != _record || _asked.isEmpty) return;
    final asked = _asked;
    _asked = const [];
    final List<Checked> results;
    try {
      results = await checkAnswer(client, d, asked);
    } on IOException {
      return; // the session reports a lost engine
    }
    if (_gone || client != _client || d.id != _record) return;
    _results = results;
    _changed();
  }

  /// How a row came out, unless it was changed since.
  Checked? result(CheckFields row) {
    if (row.blank) return null;
    final value = row.value;
    return _results.where((r) => r.check == value).firstOrNull;
  }

  /// How many hold, to show behind the title. Empty while that is not known of
  /// all of them.
  String get outcome {
    final all = [
      for (final r in rows)
        if (!r.blank) result(r),
    ];
    return all.isEmpty || all.contains(null) ? '' : ' ${all.where((r) => r!.held).length}/${all.length}';
  }

  void dispose() {
    _gone = true;
    for (final r in [...rows, ..._removed]) {
      r.dispose();
    }
  }
}

class ChecksView extends StatelessWidget {
  const ChecksView({super.key, required this.rows});

  final CheckRows rows;

  Widget _result(AppLocalizations t, Palette p, Checked? c) => SizedBox(
    width: 28,
    child: c == null
        ? null
        : Tooltip(
            message: c.held ? t.checkHolds(_foundText(t, c)) : checkedText(t, c),
            child: Icon(
              c.held ? CupertinoIcons.checkmark : CupertinoIcons.exclamationmark_circle,
              size: 14,
              color: c.held ? p.success : p.danger,
            ),
          ),
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    return ListView(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
      children: [
        for (final row in rows.rows)
          Padding(
            key: ObjectKey(row),
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                Choice<CheckOf>(
                  width: 120,
                  filled: true,
                  tooltip: t.checkWhat,
                  value: row.of,
                  options: [for (final of in CheckOf.values) (of, _placeName(t, of))],
                  onChoose: (v) => row.of = v,
                ),
                const SizedBox(width: 6),
                if (row.of != CheckOf.status) ...[
                  Expanded(
                    child: Field(
                      controller: row.at,
                      hint: row.of == CheckOf.header ? 'Content-Type' : 'data.id',
                      mono: true,
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Choice<CheckHow>(
                  width: 110,
                  filled: true,
                  tooltip: t.checkWay,
                  value: row.how,
                  options: [for (final how in row.of.ways) (how, _wayName(t, how))],
                  onChoose: (v) => row.how = v,
                ),
                const SizedBox(width: 6),
                Expanded(
                  child: row.how == CheckHow.exists
                      ? const SizedBox()
                      : Field(controller: row.text, hint: row.of == CheckOf.status ? '200' : t.fieldValue, mono: true),
                ),
                _result(t, p, rows.result(row)),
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
          child: Tooltip(
            message: t.checksHelp,
            child: TextButton(onPressed: rows.add, child: Text(t.addCheck)),
          ),
        ),
      ],
    );
  }
}
