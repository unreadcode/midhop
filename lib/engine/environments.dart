import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'http_file.dart';

/// The file of an environment is no JSON object with objects in it.
class BadEnvironments implements Exception {
  BadEnvironments(this.path);
  final String path;
}

enum EnvironmentProblem { noName, sameName, badVariable, sameVariable }

/// What was typed cannot be kept: [name] is wrong or there twice.
class EnvironmentError implements Exception {
  EnvironmentError(this.problem, [this.name = '']);
  final EnvironmentProblem problem;
  final String name;
}

/// A variable of an environment. A [private] one is in the file that is not
/// meant for others.
class EnvironmentValue {
  EnvironmentValue(this.name, this.value, {this.private = false});
  final String name, value;
  final bool private;
}

/// An environment to edit, and what it was called before, if it is not new.
class Environment {
  Environment(this.name, this.values, {this.was});
  final String name;
  final String? was;
  final List<EnvironmentValue> values;
}

class _EnvironmentFile {
  _EnvironmentFile(this.path) {
    final file = File(path);
    if (!file.existsSync()) return;
    text = utf8.decode(file.readAsBytesSync());
    final plain = text!.startsWith('\ufeff') ? text!.substring(1) : text!;
    if (plain.trim().isEmpty) return;
    json = jsonDecode(plain) as Map<String, dynamic>;
  }

  final String path;

  /// Null if there is no such file.
  String? text;
  Map<String, dynamic> json = {};

  Map<String, dynamic>? of(String? name) => switch (json[name]) {
    final Map<String, dynamic> m => m,
    _ => null,
  };
}

/// Values for the variables of .http files, in the files that the JetBrains
/// editors and Visual Studio use as well.
class Environments {
  Environments._(this._public, this._private, [this.bad = '']);

  /// Those for the requests in the file [path]. As in the editors, the nearest
  /// files count: next to it, or in a folder above within the same repository.
  factory Environments.near(String path) {
    final home = File(path).absolute.parent;
    String? find(String name) {
      for (var d = home; ; d = d.parent) {
        final file = '${d.path}${Platform.pathSeparator}$name';
        if (File(file).existsSync()) return file;
        final top =
            FileSystemEntity.typeSync('${d.path}${Platform.pathSeparator}.git') != FileSystemEntityType.notFound;
        if (top || d.parent.path == d.path) return null;
      }
    }

    final public = find(publicName), private = find(privateName);
    String beside(String? other, String name) =>
        '${other == null ? home.path : File(other).parent.path}${Platform.pathSeparator}$name';
    final paths = (public ?? beside(private, publicName), private ?? beside(public, privateName));
    var reading = paths.$1;
    try {
      final first = _EnvironmentFile(paths.$1);
      reading = paths.$2;
      return Environments._(first, _EnvironmentFile(paths.$2));
    } on Object catch (e) {
      if (e is! FormatException && e is! TypeError && e is! FileSystemException) rethrow;
      return Environments._(null, null, reading);
    }
  }

  static const publicName = 'http-client.env.json', privateName = 'http-client.private.env.json';

  /// The environment whose values are there for all of them.
  static const shared = r'$shared';

  /// Counts how often some were saved, for whoever shows them.
  static final saved = ValueNotifier(0);

  final _EnvironmentFile? _public, _private;

  /// The file that cannot be read, or empty.
  final String bad;

  String get path => _public?.path ?? bad;
  String get privatePath => _private?.path ?? bad;

  List<String> get names => namesBut(null);

  /// The names in those of the files that are not files of [other], too.
  List<String> namesBut(Environments? other) => {
    for (final file in [?_public, ?_private])
      if (other == null || file.path != other.path && file.path != other.privatePath)
        for (final MapEntry(:key, :value) in file.json.entries)
          if (value is Map && key != shared) key,
  }.toList();

  /// The values of an environment by name. What is within others goes by its
  /// path, such as "client.host".
  Map<String, String> values(String name) {
    final out = <String, String>{};
    void add(String at, Object? v) {
      if (v is Map<String, dynamic>) {
        v.forEach((k, v) => add(at.isEmpty ? k : '$at.$k', v));
      } else if (v is String || v is num || v is bool) {
        out[at] = '$v';
      }
    }

    add('', _public?.of(name));
    add('', _private?.of(name));
    return out;
  }

  static bool _simple(Object? v) => v is String || v is num || v is bool;

  /// All of them to edit, the shared one first. Values that are not simple are
  /// left out, and stay when the rest is saved.
  List<Environment> toEdit() => [
    for (final name in [shared, ...names])
      Environment(name, was: name, [
        for (final (file, private) in [(_public, false), (_private, true)])
          for (final MapEntry(:key, :value) in (file?.of(name) ?? const {}).entries)
            if (_simple(value)) EnvironmentValue(key, '$value', private: private),
      ]),
  ];

  static final _variable = RegExp(r'^[^\s{}$][^\s{}]*$');

  static bool isVariable(String name) => _variable.hasMatch(name);

  static void _check(List<Environment> list) {
    final names = <String>{};
    for (final e in list) {
      if (e.name.isEmpty) throw EnvironmentError(EnvironmentProblem.noName);
      if (!names.add(e.name)) throw EnvironmentError(EnvironmentProblem.sameName, e.name);
      final variables = <(String, bool)>{};
      for (final v in e.values) {
        if (!_variable.hasMatch(v.name)) throw EnvironmentError(EnvironmentProblem.badVariable, v.name);
        if (!variables.add((v.name, v.private))) throw EnvironmentError(EnvironmentProblem.sameVariable, v.name);
      }
    }
  }

  /// Keeps values in an environment, or in the shared one if [name] is empty.
  /// They go to the private file.
  void put(String name, Map<String, String> values) {
    final at = name.isEmpty ? shared : name, all = toEdit();
    if (!all.any((e) => e.name == at)) all.add(Environment(at, []));
    save([
      for (final e in all)
        e.name != at
            ? e
            : Environment(e.name, was: e.was, [
                for (final v in e.values)
                  if (!v.private || !values.containsKey(v.name)) v,
                for (final MapEntry(:key, :value) in values.entries) EnvironmentValue(key, value, private: true),
              ]),
    ]);
  }

  /// Writes the files that change. Those that are not in [list] any more go.
  void save(List<Environment> list) {
    final public = _public, private = _private;
    if (public == null || private == null) throw BadEnvironments(bad);
    _check(list);
    final texts = [_text(public, list, false), _text(private, list, true)];
    for (final file in [public, private]) {
      final now = File(file.path);
      if ((now.existsSync() ? utf8.decode(now.readAsBytesSync()) : null) != file.text) throw ChangedMeanwhile();
    }
    for (final (i, file) in [public, private].indexed) {
      if (texts[i] case final text?) File(file.path).writeAsStringSync(text, flush: true);
    }
    saved.value++;
  }

  /// The new text of a file, or null if it stays as it is.
  static String? _text(_EnvironmentFile file, List<Environment> list, bool private) {
    final out = <String, dynamic>{};
    for (final e in list) {
      final old = file.of(e.was);
      final mine = {
        for (final v in e.values)
          if (v.private == private) v.name: v.value,
      };
      // One without values is still one.
      final only = !private && e.values.isEmpty && e.name != shared;
      if (old == null && mine.isEmpty && !only) continue;
      out[e.name] = {
        for (final MapEntry(:key, :value) in (old ?? const <String, dynamic>{}).entries)
          if (mine[key] case final now?) key: '$value' == now ? value : now else if (!_simple(value)) key: value,
        for (final MapEntry(:key, :value) in mine.entries)
          if (old == null || !old.containsKey(key)) key: value,
      };
    }
    for (final MapEntry(:key, :value) in file.json.entries) {
      if (value is! Map) out.putIfAbsent(key, () => value);
    }
    if (jsonEncode(out) == jsonEncode(file.json)) return null;
    return '${const JsonEncoder.withIndent('  ').convert(out)}\n';
  }
}
