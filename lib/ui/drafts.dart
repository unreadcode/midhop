import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../engine/client.dart';
import '../engine/http_file.dart';
import '../engine/library.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../engine/written.dart';
import 'favorites.dart';

/// A request that is being written, on a page of its own in the main window.
class RequestDraft extends ChangeNotifier {
  RequestDraft({this.from, this.body, this._source, this._saved, this.group, this.written})
    : _name = written?.name ?? '';

  /// The same once more, after its tab was closed.
  RequestDraft again() =>
      RequestDraft(from: from, body: body, source: _source, saved: _saved, group: group, written: written);

  /// What was typed so far. A page that opens goes on with it.
  Written? written;

  /// Whether it started from a captured request, maybe before a restart.
  bool get captured => from != null || (written?.captured ?? false);

  /// The captured request that it starts from, with its body.
  final Detail? from;
  final BodyData? body;

  /// The file that it is meant for, if it is not kept yet.
  final String? group;

  /// Where it is kept, and as what.
  HttpSource? get source => _source;
  Saved? get saved => _saved;
  HttpSource? _source;
  Saved? _saved;

  /// What the user calls it before it is kept.
  String get name => _saved?.name ?? _name;
  String _name;

  void rename(String name) {
    _name = name.replaceAll(RegExp(r'\s+'), ' ').trim();
    notifyListeners();
  }

  void keptAs(HttpSource? source, Saved? saved) {
    if (saved == null) _name = name; // it can be kept again
    _source = source;
    _saved = saved;
    notifyListeners();
  }

  bool isFor(String path, Saved r) => _source?.path == path && (_saved?.same(r) ?? false);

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

/// What is open goes on with a kept request where it is [now], in the file [to].
Future<void> followKept(EngineSession session, String path, Saved r, String to, Saved now) async {
  final library = libraryOf(session);
  await library.load();
  session.sentFrom.updateAll((_, from) => from.$1 == path && from.$2.same(r) ? (to, now) : from);
  Drafts.of(session).moved(path, r, library.at(to), now);
}

/// Gives a kept request another name in its file.
Future<void> renameKept(EngineSession session, HttpSource source, Saved r, String name) async {
  final now = r.named(name);
  if (now.name.isEmpty || now.name == r.name) return;
  await source.change(old: r, to: now);
  await followKept(session, source.path, r, source.path, now);
}

/// The requests that are being written, and whether they are shown in place of
/// the captured ones.
class Drafts extends ChangeNotifier {
  Drafts._(EngineSession session)
    : _library = libraryOf(session),
      _path = '${File(session.favorites).parent.path}${Platform.pathSeparator}drafts.json' {
    _restore();
  }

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
      if (list.where((d) => d.isFor(draft.source!.path, saved)).firstOrNull case final same?) return show(same);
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
    if (list.isEmpty) return open(RequestDraft());
    show(current!);
  }

  /// A kept request, or a whole file if [r] is null, is now in [to], or gone.
  void moved(String path, Saved? r, HttpSource? to, [Saved? now]) {
    save();
    for (final d in [...list, ..._closed]) {
      if (r == null ? d.source?.path == path : d.isFor(path, r)) {
        d.keptAs(to, to == null ? null : now ?? d.saved);
      }
    }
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
    if (_closed.isNotEmpty) open(_closed.removeLast());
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
                  if ((d.source, d.saved) case (final source?, final saved?)) ...{
                    'path': source.path,
                    'saved': savedToJson(saved),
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
          saved = there.file.requests.where(was.same).firstOrNull;
          // One that is gone or was changed elsewhere can be kept anew.
          saved == null ? group = path : source = there;
        }
        if (group != null && !(_library.isOwn(group) && File(group).existsSync())) group = null;
        list.add(RequestDraft(source: source, saved: saved, group: group, written: written));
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
