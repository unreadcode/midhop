import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('midhop/window');

/// On macOS the app draws its own title bar, see MainFlutterWindow.swift.
bool get drawsTitleBar => defaultTargetPlatform == TargetPlatform.macOS;

/// Asks for an existing file. Returns null if the user cancels, or if this
/// system has no dialog for it yet. With [folders], one of those will do, too.
Future<String?> pickFile({bool folders = false}) => _path('pickFile', folders ? 'folders' : null);

/// Asks where to save a file.
Future<String?> pickSave(String name) => _path('pickSave', name);

Future<String?> _path(String method, [String? argument]) async {
  try {
    return await _channel.invokeMethod<String>(method, argument);
  } on MissingPluginException {
    return null;
  }
}

/// Opens a page in the browser. Returns false if that did not work.
Future<bool> openPage(String url) async {
  final (program, arguments) = switch (defaultTargetPlatform) {
    TargetPlatform.macOS => ('/usr/bin/open', [url]),
    TargetPlatform.windows => ('rundll32', ['url.dll,FileProtocolHandler', url]),
    _ => ('xdg-open', [url]),
  };
  try {
    return (await Process.run(program, arguments)).exitCode == 0;
  } on ProcessException {
    return false;
  }
}

/// The icon of a program as PNG. Returns null where the system has none to give.
Future<Uint8List?> programIcon(String path) async {
  try {
    return await _channel.invokeMethod<Uint8List>('icon', path);
  } on MissingPluginException {
    return null;
  }
}

/// Gives the title bar and the dialogs of the system the look of the app:
/// "dark", "light" or "system".
Future<void> setAppearance(String name) async {
  try {
    await _channel.invokeMethod<void>('appearance', name);
  } on MissingPluginException {
    // Only macOS needs this.
  }
}

/// Whether [pickFile] and [pickSave] work here.
bool get hasFileDialogs => defaultTargetPlatform == TargetPlatform.macOS;

/// A strip at the top of the window. Its empty parts move the window.
class WindowBar extends StatelessWidget {
  const WindowBar({super.key, this.child});

  final Widget? child;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      if (drawsTitleBar)
        // Behind the controls: around them, waiting for a second click would
        // delay every first one.
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          excludeFromSemantics: true,
          onPanStart: (_) => unawaited(_channel.invokeMethod<void>('drag')),
          onDoubleTap: () => unawaited(_channel.invokeMethod<void>('doubleClick')),
        ),
      ?child,
    ],
  );
}
