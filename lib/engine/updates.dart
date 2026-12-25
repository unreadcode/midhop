import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'client.dart';
import 'models.dart';
import 'prefs.dart';

/// Knows whether there is a newer release. It asks when the app starts and
/// once a day, unless the user does not want that.
class Updates extends ChangeNotifier {
  Updates(this._prefs, this._ask, {this._now = DateTime.now});

  final Prefs _prefs;
  final Future<Release?> Function() _ask;
  final DateTime Function() _now;

  static const _every = Duration(days: 1);

  /// How soon it tries again, for example after the network was away.
  static const _again = Duration(hours: 1);

  Timer? _timer;
  DateTime? _answered;
  bool _asking = false, _disposed = false;

  /// The newest release, if it is newer than this app.
  Release? get newer => _newer;
  Release? _newer;

  bool get on => _prefs.updates;

  void turn(bool on) {
    if (on == _prefs.updates) return;
    _prefs
      ..updates = on
      ..save();
    _answered = null;
    _newer = null;
    notifyListeners();
    if (on) unawaited(check());
  }

  /// Called whenever an engine is ready to ask.
  void start() {
    if (_disposed) return;
    _timer ??= Timer.periodic(_again, (_) => unawaited(check()));
    unawaited(check());
  }

  Future<void> check() async {
    // Short of a day by a little, or the hourly timer would miss it.
    final due = _answered?.add(_every - const Duration(minutes: 5));
    if (!on || _asking || due != null && _now().isBefore(due)) return;
    _asking = true;
    try {
      final found = await _ask();
      if (_disposed || !on) return;
      _answered = _now();
      _newer = found;
      notifyListeners();
    } on EngineError catch (e) {
      debugPrint('updates: $e'); // nothing that the user has to know
    } on IOException catch (e) {
      debugPrint('updates: $e');
    } finally {
      _asking = false;
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _timer?.cancel();
    super.dispose();
  }
}
