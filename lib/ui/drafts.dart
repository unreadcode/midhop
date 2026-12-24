import 'package:flutter/widgets.dart';

import '../engine/client.dart';
import '../engine/http_file.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import 'favorites.dart';

/// A request that is being written, on a page of its own in the main window.
class RequestDraft extends ChangeNotifier {
  RequestDraft({this.from, this.body, this._source, this._saved, this.group});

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
  String _name = '';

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
  Drafts._();

  static final _all = Expando<Drafts>();
  static Drafts of(EngineSession session) => _all[session] ??= Drafts._();

  final list = <RequestDraft>[];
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
    for (final d in list) {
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
    if (draft == current) current = list.isEmpty ? null : list[at < list.length ? at : at - 1];
    notifyListeners();
    _dispose(draft);
  }

  /// Its page goes with the next frame.
  static void _dispose(RequestDraft draft) => WidgetsBinding.instance.addPostFrameCallback((_) => draft.dispose());
}
