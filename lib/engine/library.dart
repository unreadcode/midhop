import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'http_file.dart';

/// There is a group with this name.
class GroupExists implements Exception {
  GroupExists(this.name);
  final String name;
}

/// The requests that the user keeps. Each group is a .http file next to the
/// one for the requests without a group, so they all share the environments
/// there. Files from elsewhere can be groups as well.
class Library extends ChangeNotifier {
  Library(this.own, this._others);

  /// The file for the requests that are in no group.
  final String own;
  final List<String> Function() _others;

  HttpSource? _loose;
  List<HttpSource> groups = const [];
  int _loads = 0;

  /// The requests without a group, or null before the first look.
  HttpSource? get loose => _loose;
  List<HttpSource> get all => [?_loose, ...groups];

  /// The file [path] as it was read last.
  HttpSource at(String path) => all.where((s) => s.path == path).firstOrNull ?? HttpSource(path, HttpFile.parse(''));

  String get _home => File(own).parent.path;

  /// Whether the file belongs to the app, and not to the user.
  bool isOwn(String path) => File(path).parent.path == _home;

  Future<void> load() async {
    final now = ++_loads;
    final home = Directory(_home);
    var mine = <String>[];
    try {
      mine = [
        if (home.existsSync())
          for (final f in home.listSync())
            if (f is File && f.path.endsWith(_suffix) && f.path != own) f.path,
      ]..sort((a, b) => nameOf(a).toLowerCase().compareTo(nameOf(b).toLowerCase()));
    } on FileSystemException catch (e) {
      debugPrint('library: $e'); // reading the file for the rest tells the user
    }
    final read = await Future.wait([
      HttpSource.load(own, mayMiss: true),
      for (final path in {...mine, ..._others()}) HttpSource.load(path),
    ]);
    if (now != _loads) return;
    _loose = read.first;
    groups = read.sublist(1);
    notifyListeners();
  }

  static const _suffix = '.http';
  static final _unfit = RegExp(r'[%/\\:*?"<>|\x00-\x1f]|^\.|[. ]$');
  static final _device = RegExp(r'^(con|prn|aux|nul|com\d|lpt\d|favorites)$', caseSensitive: false);

  static String _code(String c) => '%${c.codeUnitAt(0).toRadixString(16).padLeft(2, '0')}';

  /// The name of the group in the file [path], which may have characters that
  /// a file name cannot.
  static String nameOf(String path) {
    var name = path.split(Platform.pathSeparator).last;
    if (name.endsWith(_suffix)) name = name.substring(0, name.length - _suffix.length);
    return name.replaceAllMapped(RegExp('%([0-9a-f]{2})'), (m) => String.fromCharCode(int.parse(m[1]!, radix: 16)));
  }

  String _pathFor(String name) {
    var file = name.trim().replaceAll(RegExp(r'\s+'), ' ').replaceAllMapped(_unfit, (m) => _code(m[0]!));
    if (_device.hasMatch(file)) file = '${_code(file[0])}${file.substring(1)}';
    return '$_home${Platform.pathSeparator}$file$_suffix';
  }

  /// Adds a group with what is in its file. If that or what comes [then] fails,
  /// there is none.
  Future<String> addGroup(String name, [String text = '', void Function()? then]) async {
    final path = _pathFor(name), file = File(path);
    if (file.existsSync()) throw GroupExists(name.trim());
    writeOrRestore(file, text, then);
    await load();
    return path;
  }

  /// Adds a group with what is in its file, under a name like [name] that is
  /// free. The caller loads.
  Future<String> addNewGroup(String name, String text) async {
    // A file name may have 255 bytes.
    while (utf8.encode(_pathFor(name).split(Platform.pathSeparator).last).length > 200) {
      name = String.fromCharCodes(name.runes.take(name.runes.length - 1));
    }
    var path = _pathFor(name);
    for (var i = 2; File(path).existsSync(); i++) {
      path = _pathFor('$name $i');
    }
    File(path).writeAsStringSync(text, flush: true);
    return path;
  }

  Future<String> renameGroup(String path, String name) async {
    final to = _pathFor(name);
    if (to == path) return path;
    // The same file under another spelling is fine where case does not count.
    if (File(to).existsSync() && to.toLowerCase() != path.toLowerCase()) throw GroupExists(name.trim());
    File(path).renameSync(to);
    await load();
    return to;
  }

  Future<void> removeGroup(String path) async {
    if (!isOwn(path) || path == own) throw ArgumentError.value(path);
    File(path).deleteSync();
    await load();
  }

  /// Moves a request to another file, at its end.
  Future<void> move(HttpSource from, Saved r, String to) async {
    await at(to).change(to: r);
    await from.change(old: r);
  }
}
