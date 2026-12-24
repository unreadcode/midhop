import 'dart:io';

/// Finds the engine's files and starts it.
class EngineLauncher {
  EngineLauncher({Map<String, String>? environment}) : _env = environment ?? Platform.environment;

  final Map<String, String> _env;

  /// The data directory, chosen the same way as in engine/internal/home.
  String get directory {
    final custom = _env['MIDHOP_HOME'];
    if (custom != null && custom.isNotEmpty) return custom;
    if (Platform.isWindows) return '${_env['APPDATA']}\\midhop';
    if (Platform.isMacOS) return '${_env['HOME']}/Library/Application Support/midhop';
    return '${_env['XDG_CONFIG_HOME'] ?? '${_env['HOME']}/.config'}/midhop';
  }

  /// A data directory of its own means a trial, which leaves the computer's
  /// settings alone until the user turns capturing on.
  bool get trial => _env['MIDHOP_HOME']?.isNotEmpty ?? false;

  String get socketPath => '$directory${Platform.pathSeparator}control.sock';

  /// The engine shipped next to this app or, in a source checkout, the one
  /// built into bin/.
  String? find() {
    final custom = _env['MIDHOP_ENGINE'];
    if (custom != null && custom.isNotEmpty) return File(custom).existsSync() ? custom : null;
    final name = Platform.isWindows ? 'midhop.exe' : 'midhop';
    var dir = File(Platform.resolvedExecutable).parent;
    // Named differently from the app, to tell them apart in a list of processes.
    final shipped = File('${dir.parent.path}/Resources/midhop-engine');
    if (Platform.isMacOS && shipped.existsSync()) return shipped.path;
    while (dir.path != dir.parent.path) {
      final built = File('${dir.path}/bin/$name');
      if (built.existsSync()) return built.path;
      dir = dir.parent;
    }
    return null;
  }

  /// Starts the engine on its own, so it outlives a crash of this app. Returns
  /// its process ID.
  Future<int> start(String engine) async =>
      (await Process.start(engine, ['serve', '--managed'], environment: _env, mode: ProcessStartMode.detached)).pid;

  /// Whether a process still runs. This signal does nothing to one that does.
  bool runs(int pid) => Platform.isWindows || Process.killPid(pid, ProcessSignal.sigcont);

  /// The last thing the engine said, which is why it stopped.
  Future<String> lastMessage() async {
    try {
      final lines = await File('$directory${Platform.pathSeparator}engine.log').readAsLines();
      final last = lines.lastWhere((l) => l.trim().isNotEmpty, orElse: () => '');
      return last.replaceFirst(RegExp('^midhop: '), '');
    } on FileSystemException {
      return '';
    }
  }
}
