import 'dart:io';

import 'environments.dart';
import 'library.dart';

/// The file is nothing that can be brought along.
class NotImportable implements Exception {}

/// What could not be brought along.
enum LeftOut { request, auth, script, body, file, variable, reference }

/// Requests from another program or a description, on their way into groups.
class Imported {
  Imported(this.name);

  final String name;

  /// The values that come with them, or those of an environment.
  final variables = <String, String>{};
  bool isEnvironment = false, isGlobal = false;

  final groups = <ImportedGroup>[];

  /// What is missing, and in which requests or by which names.
  final left = <LeftOut, Set<String>>{};

  int get count => groups.fold(0, (n, g) => n + g.requests.length);

  void miss(LeftOut what, String where) => (left[what] ??= {}).add(where);

  /// Names have no spaces here.
  static String variableName(String name) => name.trim().replaceAll(RegExp(r'\s+'), '_');

  /// Keeps everything, or nothing if that fails. Returns the new groups, or
  /// the name of the new environment.
  Future<(List<String>, String)> keepIn(Library library) async {
    final all = Environments.near(library.own);
    if (all.bad.isNotEmpty) throw BadEnvironments(all.bad);
    if (isEnvironment && !isGlobal) {
      final base = name.trim().isEmpty ? 'Import' : name.trim(), taken = {...all.names, Environments.shared};
      var to = base;
      for (var i = 2; taken.contains(to); i++) {
        to = '$base $i';
      }
      all.put(to, variables);
      return (const <String>[], to);
    }
    // What is there already is not touched: the others only count in the files
    // of these groups, where they come first.
    final there = all.values(Environments.shared), shared = <String, String>{}, own = <String, String>{};
    for (final MapEntry(:key, :value) in variables.entries) {
      if (!there.containsKey(key)) {
        shared[key] = value;
      } else if (there[key] != value) {
        isGlobal ? miss(LeftOut.variable, key) : own[key] = value;
      }
    }
    final added = <String>[];
    try {
      for (final g in groups) {
        final lines = <String>[];
        for (final MapEntry(:key, :value) in {...own, ...g.variables}.entries) {
          RegExp(r'^[\w.-]+$').hasMatch(key) && !value.contains(RegExp('[\r\n]')) && value.trim() == value
              ? lines.add('@$key = $value\n')
              : miss(LeftOut.variable, key);
        }
        added.add(
          await library.addNewGroup(g.path.join(' / '), [if (lines.isNotEmpty) lines.join(), ...g.requests].join('\n')),
        );
      }
      if (shared.isNotEmpty) all.put('', shared);
    } on Object {
      for (final path in added) {
        File(path).deleteSync();
      }
      await library.load();
      rethrow;
    }
    await library.load();
    return (added, '');
  }
}

/// A group by its [path]: what it comes from, then folders or a tag. The
/// requests are as they go into the file.
class ImportedGroup {
  ImportedGroup(this.path, this.variables);

  final List<String> path;
  final Map<String, String> variables;
  final requests = <String>[];
}
