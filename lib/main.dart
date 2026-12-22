import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import 'engine/launcher.dart';
import 'engine/session.dart';
import 'l10n/app_localizations.dart';
import 'ui/home.dart';
import 'ui/palette.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(ShuntApp(session: EngineSession(EngineLauncher())));
}

class ShuntApp extends StatefulWidget {
  const ShuntApp({super.key, required this.session});

  final EngineSession session;

  @override
  State<ShuntApp> createState() => _ShuntAppState();
}

class _ShuntAppState extends State<ShuntApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      // Quitting gives the system proxy back. The engine does that itself, so
      // it is enough that it got the message.
      onExitRequested: () async {
        await widget.session.quit();
        return AppExitResponse.exit;
      },
    );
    unawaited(widget.session.connect());
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    widget.session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'shunt',
    debugShowCheckedModeBanner: false,
    theme: buildTheme(Brightness.light),
    darkTheme: buildTheme(Brightness.dark),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Home(session: widget.session),
  );
}
