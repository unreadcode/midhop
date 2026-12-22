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
      detail = (j['detail'] as num?)?.toDouble() ?? detail;
      if (j['appearance'] case final String a when appearances.contains(a)) appearance.value = a;
      recent = (j['recent'] as List? ?? const []).cast<String>().take(_mostRecent).toList();
    } on Object {
      // The defaults stay.
    }
  }

  static const _mostRecent = 6;

  final String _path;
  Timer? _saving;

  static const appearances = ['dark', 'light', 'system'];

  final appearance = ValueNotifier('dark');

  /// The width of the sidebar.
  double sidebar = 212;

  /// The share of the detail in the rest of the window.
  double detail = .42;

  /// What was searched for, the latest first.
  List<String> recent = [];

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
        jsonEncode({'appearance': appearance.value, 'sidebar': sidebar, 'detail': detail, 'recent': recent}),
      );
    } on FileSystemException {
      // See above.
    }
  }
}
