import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

const _channel = MethodChannel('shunt/window');

/// On macOS the app draws its own title bar, see MainFlutterWindow.swift.
bool get drawsTitleBar => defaultTargetPlatform == TargetPlatform.macOS;

/// Asks for an existing file. Returns null if the user cancels, or if this
/// system has no dialog for it yet.
Future<String?> pickFile() => _path('pickFile');

/// Asks where to save a file.
Future<String?> pickSave(String name) => _path('pickSave', name);

Future<String?> _path(String method, [String? argument]) async {
  try {
    return await _channel.invokeMethod<String>(method, argument);
  } on MissingPluginException {
    return null;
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
