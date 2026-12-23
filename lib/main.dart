import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import 'engine/launcher.dart';
import 'engine/session.dart';
import 'l10n/app_localizations.dart';
import 'ui/home.dart';
import 'ui/palette.dart';
import 'ui/window.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  final launcher = EngineLauncher();
  runApp(ShuntApp(session: EngineSession(launcher)..capturing = !launcher.trial));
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
      // The user may come back from the keychain.
      onResume: () => unawaited(widget.session.loadCertificate()),
    );
    widget.session.prefs.appearance.addListener(_appearance);
    _appearance();
    unawaited(widget.session.connect());
  }

  void _appearance() => unawaited(setAppearance(widget.session.prefs.appearance.value));

  @override
  void dispose() {
    widget.session.prefs.appearance.removeListener(_appearance);
    _lifecycle.dispose();
    widget.session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: widget.session.prefs.appearance,
    builder: (_, look, home) => MaterialApp(
      title: 'shunt',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light),
      darkTheme: buildTheme(Brightness.dark),
      themeMode: switch (look) {
        'light' => ThemeMode.light,
        'system' => ThemeMode.system,
        _ => ThemeMode.dark,
      },
      themeAnimationDuration: Duration.zero,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    ),
    child: Home(session: widget.session),
  );
}
