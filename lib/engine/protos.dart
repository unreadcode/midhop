import 'package:flutter/foundation.dart';

import 'format.dart';
import 'prefs.dart';
import 'proto_schema.dart';

/// The user's .proto files, and which message each address has.
class Protos extends ChangeNotifier {
  Protos(this._prefs);

  static const _mostChoices = 200;

  final Prefs _prefs;
  int _asked = 0;
  bool _disposed = false;

  ProtoSchema schema = ProtoSchema();

  List<String> get paths => _prefs.protos;

  /// Reads the files at [paths] again, and those from now on.
  Future<void> use(List<String> paths) async {
    if (!listEquals(paths, _prefs.protos)) {
      _prefs
        ..protos = paths
        ..save();
    }
    final asked = ++_asked;
    final read = paths.isEmpty ? ProtoSchema() : await compute(ProtoSchema.load, paths);
    if (asked == _asked) show(read);
  }

  void show(ProtoSchema read) {
    if (_disposed) return;
    schema = read;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  static String _key(String url, bool response) {
    final (host, path) = splitUrl(url);
    return '${response ? '<' : '>'} $host${path.split('?').first}';
  }

  /// What the user chose for an address: a type, "" for none, or null if
  /// nothing or something that is gone.
  String? chosen(String url, {required bool response}) {
    final type = _prefs.protoTypes[_key(url, response)];
    return type == '' || schema.messages.containsKey(type) ? type : null;
  }

  void choose(String url, String type, {required bool response}) {
    final key = _key(url, response), all = _prefs.protoTypes;
    all.remove(key);
    all[key] = type; // now the latest
    while (all.length > _mostChoices) {
      all.remove(all.keys.first);
    }
    _prefs.save();
  }
}
