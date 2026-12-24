import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'sheet.dart';
import 'windows.dart';

/// Everything that has a key. The keys, the menus and the help all come from
/// here, so that they agree.
enum Command {
  filter(LogicalKeyboardKey.keyF),
  findInBody(LogicalKeyboardKey.keyF, shift: true),
  compose(LogicalKeyboardKey.keyN),
  reopen(LogicalKeyboardKey.keyT, shift: true),
  import(LogicalKeyboardKey.keyO),
  resend(LogicalKeyboardKey.keyR),
  editResend(LogicalKeyboardKey.keyE),
  favorite(LogicalKeyboardKey.keyS),
  favorites(LogicalKeyboardKey.keyB),
  copyUrl(LogicalKeyboardKey.keyC),
  copyCurl(LogicalKeyboardKey.keyC, shift: true),
  mark(LogicalKeyboardKey.keyD),
  compare(LogicalKeyboardKey.keyD, shift: true),
  selectAll(LogicalKeyboardKey.keyA),
  pause(LogicalKeyboardKey.keyP),
  clear(LogicalKeyboardKey.keyK),
  rules(LogicalKeyboardKey.keyL),
  settings(LogicalKeyboardKey.comma),
  help(LogicalKeyboardKey.slash);

  const Command(this.key, {this.shift = false});

  final LogicalKeyboardKey key;
  final bool shift;

  static bool get _mac => defaultTargetPlatform == TargetPlatform.macOS;

  SingleActivator get activator => SingleActivator(key, meta: _mac, control: !_mac, shift: shift);

  /// The keys as the platform writes them.
  String get keys {
    final name = key.keyLabel;
    return _mac ? '${shift ? '⇧' : ''}⌘$name' : 'Ctrl+${shift ? 'Shift+' : ''}$name';
  }

  /// The command that a key press stands for, or null.
  static Command? of(KeyEvent e) {
    if (e is! KeyDownEvent) return null;
    final keys = HardwareKeyboard.instance;
    if (!(_mac ? keys.isMetaPressed : keys.isControlPressed) || keys.isAltPressed) return null;
    for (final c in values) {
      if (c.key == e.logicalKey && c.shift == keys.isShiftPressed) return c;
    }
    return null;
  }
}

/// The number of the detail tab that a key press stands for, from 0, or null.
int? tabOf(KeyEvent e) {
  if (e is! KeyDownEvent) return null;
  final keys = HardwareKeyboard.instance;
  if (!(Command._mac ? keys.isMetaPressed : keys.isControlPressed) || keys.isShiftPressed || keys.isAltPressed) {
    return null;
  }
  final i = e.logicalKey.keyId - LogicalKeyboardKey.digit1.keyId;
  return i >= 0 && i < 9 ? i : null;
}

String _name(AppLocalizations t, Command c) => switch (c) {
  Command.filter => t.filterKey,
  Command.findInBody => t.findInBody,
  Command.compose => t.compose,
  Command.reopen => t.reopenTab,
  Command.import => t.importHar,
  Command.resend => t.resend,
  Command.editResend => t.editResend,
  Command.favorite => t.addFavorite,
  Command.favorites => t.favorites,
  Command.copyUrl => t.copyUrl,
  Command.copyCurl => t.copyCurl,
  Command.mark => t.markKey,
  Command.compare => t.compare,
  Command.selectAll => t.selectAll,
  Command.pause => t.pauseKey,
  Command.clear => t.clear,
  Command.rules => t.rules,
  Command.settings => t.settings,
  Command.help => t.shortcuts,
};

Future<void> showShortcuts(BuildContext context) => showSheet<void>(
  context,
  kind: 'shortcuts',
  builder: (context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final mac = Command._mac;
    final rows = [
      for (final c in Command.values) (c.keys, _name(t, c)),
      (mac ? '⌘1 – ⌘9' : 'Ctrl+1 – 9', t.tabsKey),
      ('↑ ↓', t.moveKey),
      (t.openKeys, t.openKey),
      (mac ? '⇧ / ⌘' : 'Shift / Ctrl', t.pickKey),
      ('Esc', t.escapeKey),
    ];
    return Sheet(
      title: t.shortcuts,
      width: 460,
      height: 600,
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 14, 20, 12),
        children: [
          for (final (keys, name) in rows)
            SizedBox(
              height: Sizes.control,
              child: Row(
                children: [
                  Expanded(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  Text(keys, style: TextStyle(color: p.faint)),
                ],
              ),
            ),
        ],
      ),
    );
  },
);
