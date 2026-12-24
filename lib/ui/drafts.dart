import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../engine/client.dart';
import '../engine/http_file.dart';
import '../engine/library.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../engine/take.dart';
import '../engine/written.dart';
import 'favorites.dart';

/// The values to take that a [page] has when those of its request change in the
/// file, from [before] to [now]. What was typed on the page stays.
List<Take> takesAfter(List<Take> page, List<Take> before, List<Take> now) {
  final own = {
    for (final t in page)
      if (!before.contains(t)) t.name,
  };
  return [
    for (final t in page)
      if (!before.contains(t) || now.contains(t)) t,
    for (final t in now)
      if (!before.contains(t) && !own.contains(t.name)) t,
  ];
}

String oneLine(String name) => name.replaceAll(RegExp(r'\s+'), ' ').trim();

/// A request that is being written, on a page of its own in the main window.
class RequestDraft extends ChangeNotifier {
  RequestDraft({this.from, this.body, this._source, this._saved, this._group, this.placed = false, this.written})
    : _name = written?.name ?? '';

  /// The same once more, after its tab was closed.
  RequestDraft again() =>
      RequestDraft(
          from: from,
          body: body,
          source: _source,
          saved: _saved,
          group: group,
          placed: placed,
          written: written,
        )
        ..changed = changed
        .._base = _saved;

  /// What was kept when its tab was closed.
  Saved? _base;

  /// Whether more than the name and the values to take was changed since.
  bool get _outdated => switch ((_base, _saved)) {
    (final was?, final now?) => !was.named(now.name).taking(now.takes).same(now),
    _ => false,
  };

  /// What was typed so far. A page that opens goes on with it.
  Written? written;

  /// Whether it started from a captured request, maybe before a restart.
  bool get captured => from != null || (written?.captured ?? false);

  /// The captured request that it starts from, with its body.
  final Detail? from;
  final BodyData? body;

  /// The file that it is meant for, if it is not kept yet.
  String? get group => _group;
  String? _group;

  /// Whether the user chose that file and a name when it was made, so that
  /// keeping it need not ask.
  bool placed;

  void meantFor(String? group) {
    _group = group;
    notifyListeners();
  }

  /// Where it is kept, and as what.
  HttpSource? get source => _source;
  Saved? get saved => _saved;
  HttpSource? _source;
  Saved? _saved;

  /// What the user calls it before it is kept.
  String get name => _saved?.name ?? _name;
  String _name;

  void rename(String name) {
    _name = oneLine(name);
    notifyListeners();
  }

  void keptAs(HttpSource? source, Saved? saved) {
    if (saved == null) _name = name; // it can be kept again
    if (saved != null) placed = false;
    if ((written, _saved, saved) case (final typed?, final before?, final now?)) {
      written = typed.taking(takesAfter(typed.takes, before.takes, now.takes));
    }
    _source = source;
    _saved = saved;
    notifyListeners();
  }

  /// Whether it is for the request [r] of [source], and not for an equal one.
  bool isFor(HttpSource source, Saved r) {
    if (_source?.path != source.path || !(_saved?.same(r) ?? false)) return false;
    final i = source.file.requests.indexOf(r);
    return i < 0 || _source!.placeIn(source, _saved!) == i;
  }

  /// Has the keyboard when nothing else on the page does.
  final focus = FocusNode(skipTraversal: true);

  /// What its tab says.
  String method = '', title = '';

  /// Whether nothing was typed yet, and whether what is kept differs.
  bool blank = false, changed = false;

  void describe(String method, String title, {required bool blank, required bool changed}) {
    if (method == this.method && title == this.title && blank == this.blank && changed == this.changed) return;
    this.method = method;
    this.title = title;
    this.blank = blank;
    this.changed = changed;
    notifyListeners();
  }

  @override
  void dispose() {
    focus.dispose();
    super.dispose();
  }
}

/// What is open and what was sent goes on after the [change] of a file. The
/// request that was changed may be the last one of the file [to] now.
void followKept(EngineSession session, Change change, [HttpSource? to]) =>
    Drafts.of(session)._follow(change.before.path, (source, r) {
      final Change(:before, :after, :at, :place) = change;
      final i = source.placeIn(before, r);
      if (i == null) return (source, r); // changed by another program
      final p = place(i), now = p == null ? to?.file.requests.lastOrNull : after.file.requests.elementAtOrNull(p);
      if (i != at && !(now?.same(r) ?? false)) return (source, r);
      return now == null ? null : (p == null ? to! : after, now);
    });

/// The same if the file [path] is [to] now, or gone.
void followFile(EngineSession session, String path, [HttpSource? to]) {
  final drafts = Drafts.of(session);
  for (final d in [...drafts.list, ...drafts._closed]) {
    if (d.group == path) d.meantFor(to?.path);
  }
  drafts._follow(path, (source, r) {
    if (to == null) return null;
    // Its own object in that file, which tells it from equal ones.
    final at = source.placeIn(to, r);
    return (to, at == null ? r : to.file.requests[at]);
  });
}

/// Gives a kept request another name in its file.
Future<void> renameKept(EngineSession session, HttpSource source, Saved r, String name) async {
  final now = r.named(name);
  if (now.name.isEmpty || now.name == r.name) return;
  followKept(session, await source.change(old: r, to: now));
}

/// The requests that are being written, and whether they are shown in place of
/// the captured ones.
class Drafts extends ChangeNotifier {
  Drafts._(EngineSession session)
    : _session = session,
      _library = libraryOf(session),
      _path = '${File(session.favorites).parent.path}${Platform.pathSeparator}drafts.json' {
    _restore();
  }

  final EngineSession _session;
  final Library _library;
  final String _path;
  Timer? _saving;

  static final _all = Expando<Drafts>();
  static Drafts of(EngineSession session) => _all[session] ??= Drafts._(session);

  final list = <RequestDraft>[];

  /// Those whose tabs were closed, the latest last.
  final _closed = <RequestDraft>[];
  static const _mostClosed = 10;
  bool get canReopen => _closed.isNotEmpty;
  RequestDraft? current;
  bool _shown = false;

  bool get shown => _shown;

  /// Whether the page is or was open.
  bool used = false;

  void open(RequestDraft draft) {
    // A kept request is only open once.
    if (draft.saved case final saved?) {
      if (list.where((d) => d.isFor(draft.source!, saved)).firstOrNull case final same?) return show(same);
    }
    // One that nobody has written in makes room.
    final old = current;
    if (old != null && old.blank) {
      list[list.indexOf(old)] = draft;
      _dispose(old);
    } else {
      list.add(draft);
    }
    show(draft);
  }

  void show(RequestDraft draft) {
    if (draft != current) save();
    current = draft;
    _shown = used = true;
    notifyListeners();
  }

  /// Goes to where they are written.
  void showPage() {
    if (current case final draft?) return show(draft);
    _shown = used = true;
    notifyListeners();
  }

  /// Tells what is for the file [path] where its request is [now].
  void _follow(String path, (HttpSource, Saved)? Function(HttpSource, Saved) now) {
    for (final d in [...list, ..._closed]) {
      if ((d.source, d.saved) case (final source?, final saved?) when source.path == path) {
        final went = now(source, saved);
        d.keptAs(went?.$1, went?.$2);
      }
    }
    _session.sentFrom.updateAll((_, sent) => sent.$1.path == path ? now(sent.$1, sent.$2) ?? sent : sent);
    save();
  }

  /// Goes back to the captured requests. Everything stays as it is.
  void hide() {
    if (!_shown) return;
    _shown = false;
    notifyListeners();
  }

  void close(RequestDraft draft) {
    final at = list.indexOf(draft);
    if (at < 0) return;
    list.removeAt(at);
    save();
    if (!draft.blank && draft.written != null) _closed.add(draft.again());
    if (_closed.length > _mostClosed) _closed.removeAt(0).dispose();
    if (draft == current) current = list.isEmpty ? null : list[at < list.length ? at : at - 1];
    notifyListeners();
    _dispose(draft);
  }

  /// Opens the tab again that was closed last.
  void reopen() {
    if (_closed.isEmpty) return;
    final d = _closed.removeLast(), source = d.source, saved = d.saved;
    if (source == null || saved == null) return open(d);
    final same = list.where((o) => o.isFor(source, saved)).firstOrNull;
    if (!d.changed && (same != null || d._outdated)) {
      d.dispose();
      return open(RequestDraft(source: source, saved: saved));
    }
    if (d.changed && (d._outdated || (same?.changed ?? false))) {
      // It must not take the place of what came later, so it is kept anew.
      d
        ..meantFor(source.path)
        ..keptAs(null, null);
      return open(d);
    }
    if (same == null) return open(d);
    list[list.indexOf(same)] = d;
    _dispose(same);
    show(d);
  }

  /// Writes soon, once for everything that is typed in a row.
  void save() {
    _saving?.cancel();
    _saving = Timer(const Duration(milliseconds: 500), saveNow);
  }

  void saveNow() {
    if (_saving == null) return;
    _saving!.cancel();
    _saving = null;
    final open = [
      for (final d in list)
        if (d.written != null && !d.blank) d,
    ];
    final file = File(_path);
    try {
      if (open.isEmpty) {
        if (file.existsSync()) file.deleteSync();
        return;
      }
      // An old one is better than half of a new one.
      File('$_path.new')
        ..writeAsStringSync(
          jsonEncode({
            'current': open.indexWhere((d) => d == current),
            'drafts': [
              for (final d in open)
                {
                  'written': d.written!.toJson(),
                  'group': ?d.group,
                  if (d.placed) 'placed': true,
                  if ((d.source, d.saved) case (final source?, final saved?)) ...{
                    'path': source.path,
                    'saved': savedToJson(saved),
                    // Which one of equal requests.
                    'nth': source.file.requests.where(saved.same).toList().indexOf(saved),
                  },
                },
            ],
          }),
          flush: true,
        )
        ..renameSync(_path);
    } on FileSystemException catch (e) {
      debugPrint('drafts: ${e.message}');
    }
  }

  void _restore() {
    final file = File(_path);
    if (!file.existsSync()) return;
    try {
      final j = jsonDecode(file.readAsStringSync()) as Map<String, dynamic>;
      final sources = <String, HttpSource>{};
      for (final d in (j['drafts'] as List).cast<Map<String, dynamic>>()) {
        final written = Written.fromJson(d['written'] as Map<String, dynamic>);
        final path = d['path'] as String?;
        var group = d['group'] as String?;
        HttpSource? source;
        Saved? saved;
        if (path != null) {
          final was = savedFromJson(d['saved'] as Map<String, dynamic>);
          final there = sources[path] ??= HttpSource.read(path);
          final equal = there.file.requests.where(was.same).toList(), nth = d['nth'] as int? ?? -1;
          saved = nth < 0 ? equal.where((r) => !list.any((d) => d.saved == r)).firstOrNull : equal.elementAtOrNull(nth);
          // One that is gone or was changed elsewhere can be kept anew.
          saved == null ? group = path : source = there;
        }
        final open = _library.isOwn(group ?? '') || _session.prefs.httpFiles.contains(group);
        if (group != null && group != _library.own && !(open && File(group).existsSync())) {
          group = null;
        }
        final placed = d['placed'] as bool? ?? false;
        list.add(RequestDraft(source: source, saved: saved, group: group, placed: placed, written: written));
      }
      final at = j['current'] as int;
      current = list.isEmpty ? null : list[at >= 0 && at < list.length ? at : 0];
    } on Object catch (e) {
      debugPrint('drafts: ${e.runtimeType}'); // not what is in them
      try {
        file.renameSync('$_path.bad');
      } on FileSystemException {
        // Then it is written over.
      }
    }
  }

  /// Its page goes with the next frame.
  static void _dispose(RequestDraft draft) => WidgetsBinding.instance.addPostFrameCallback((_) => draft.dispose());
}
