import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// How the user arranged the window. Losing it does no harm, so problems with
/// the file are ignored.
class Prefs {
  Prefs(this._path) {
    try {
      final j = jsonDecode(File(_path).readAsStringSync()) as Map<String, dynamic>;
      sidebar = (j['sidebar'] as num?)?.toDouble() ?? sidebar;
      share = (j['share'] as num?)?.toDouble() ?? share;
      request = (j['request'] as num?)?.toDouble() ?? request;
      sources = j['sources'] as bool? ?? sources;
      beside = j['beside'] as bool? ?? beside;
      wrap.value = j['wrap'] as bool? ?? true;
      if (j['appearance'] case final String a when appearances.contains(a)) appearance.value = a;
      if (j['theme'] case final String t when themes.contains(t)) theme.value = t;
      updates = j['updates'] as bool? ?? true;
      folded = (j['folded'] as List? ?? const []).cast<String>().toSet();
      protos = (j['protos'] as List? ?? const []).cast<String>().toList();
      protoTypes = (j['proto_types'] as Map<String, dynamic>? ?? const {}).cast<String, String>();
      environment.value = j['environment'] as String? ?? '';
      httpFiles = (j['http_files'] as List? ?? const []).cast<String>().toList();
      ignored = (j['ignored'] as List? ?? const []).cast<String>().toSet();
      recent = (j['values'] as List? ?? const []).cast<String>().take(_mostRecent).toList();
    } on Object {
      // The defaults stay.
    }
  }

  static const _mostRecent = 6;

  final String _path;
  Timer? _saving;

  static const appearances = ['dark', 'light', 'system'];

  final appearance = ValueNotifier('dark');

  static const themes = ['green', 'cyan', 'blue', 'purple', 'pink'];

  /// The colour of what is on or chosen.
  final theme = ValueNotifier('green');

  /// Whether to look for newer releases.
  bool updates = true;

  /// Whether the panel with the sources is open, and its width.
  bool sources = true;
  double sidebar = 204;

  /// The share of the list beside the detail.
  double share = .55;

  /// The share of the request, next to its response.
  double request = .5;

  /// Whether the response is beside its request instead of below.
  bool beside = false;

  /// Whether long lines of a body go on below.
  final wrap = ValueNotifier(true);

  /// The closed groups of the panel with the sources.
  Set<String> folded = {};

  /// Texts that were filtered by, the latest first.
  List<String> recent = [];

  /// The .proto files and folders with them, and the message that the user
  /// chose for an address, the latest last.
  List<String> protos = [];
  Map<String, String> protoTypes = {};

  /// Files with requests that are shown with the favourites.
  List<String> httpFiles = [];

  /// The environment that gives their variables values, or empty.
  final environment = ValueNotifier('');

  /// Places that a comparison leaves out, see [Change.kind], each after the
  /// part of the request it is in and a colon.
  Set<String> ignored = {};

  void remember(String query) {
    query = query.trim();
    if (query.isEmpty || recent.firstOrNull == query) return;
    recent = [query, ...recent.where((q) => q != query)].take(_mostRecent).toList();
    save();
  }

  /// Writes soon, once for a whole drag.
  void save() {
    _saving?.cancel();
    _saving = Timer(const Duration(milliseconds: 500), saveNow);
  }

  void saveNow() {
    if (_saving == null) return;
    _saving!.cancel();
    _saving = null;
    try {
      File(_path).writeAsStringSync(
        jsonEncode({
          'appearance': appearance.value,
          'theme': theme.value,
          'updates': updates,
          'sidebar': sidebar,
          'share': share,
          'request': request,
          'sources': sources,
          'beside': beside,
          'wrap': wrap.value,
          'folded': folded.toList(),
          'values': recent,
          'protos': protos,
          'http_files': httpFiles,
          'environment': environment.value,
          'ignored': ignored.toList(),
          'proto_types': protoTypes,
        }),
      );
    } on FileSystemException {
      // See above.
    }
  }
}
