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
      list = (j['list'] as num?)?.toDouble() ?? list;
      request = (j['request'] as num?)?.toDouble() ?? request;
      sources = j['sources'] as bool? ?? sources;
      stacked = j['stacked'] as bool? ?? stacked;
      if (j['appearance'] case final String a when appearances.contains(a)) appearance.value = a;
      folded = (j['folded'] as List? ?? const []).cast<String>().toSet();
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

  /// Whether the panel with the sources is open, and its width.
  bool sources = false;
  double sidebar = 204;

  /// The width of the list.
  double list = 356;

  /// The share of the request beside its response.
  double request = .41;

  /// Whether the request is above its response instead.
  bool stacked = false;

  /// The programs whose hosts are not shown.
  Set<String> folded = {};

  /// Texts that were filtered by, the latest first.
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
        jsonEncode({
          'appearance': appearance.value,
          'sidebar': sidebar,
          'list': list,
          'request': request,
          'sources': sources,
          'stacked': stacked,
          'folded': folded.toList(),
          'values': recent,
        }),
      );
    } on FileSystemException {
      // See above.
    }
  }
}
