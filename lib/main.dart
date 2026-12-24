import 'dart:async';
import 'dart:ui';

import 'package:flutter/material.dart';

import 'engine/cookies.dart';
import 'engine/launcher.dart';
import 'engine/session.dart';
import 'l10n/app_localizations.dart';
import 'ui/drafts.dart';
import 'ui/home.dart';
import 'ui/palette.dart';
import 'ui/window.dart';
import 'ui/windows.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final launcher = EngineLauncher();
  final app = MidhopApp(session: EngineSession(launcher)..capturing = !launcher.trial);
  await Windows.instance.start();
  Windows.instance.available ? runWidget(app) : runApp(app);
}

class MidhopApp extends StatefulWidget {
  const MidhopApp({super.key, required this.session});

  final EngineSession session;

  @override
  State<MidhopApp> createState() => _MidhopAppState();
}

class _MidhopAppState extends State<MidhopApp> {
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(
      // Quitting gives the system proxy back. The engine does that itself, so
      // it is enough that it got the message.
      onExitRequested: () async {
        Drafts.of(widget.session).saveNow();
        Cookies.of(widget.session).saveNow();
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
  Widget build(BuildContext context) {
    final home = Home(session: widget.session);
    return Windows.instance.available ? WindowsView(home: home, app: _app) : _app(home);
  }

  Widget _app(Widget home) => ListenableBuilder(
    listenable: Listenable.merge([widget.session.prefs.appearance, widget.session.prefs.theme]),
    builder: (_, home) => MaterialApp(
      title: 'Midhop',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(Brightness.light, widget.session.prefs.theme.value),
      darkTheme: buildTheme(Brightness.dark, widget.session.prefs.theme.value),
      themeMode: switch (widget.session.prefs.appearance.value) {
        'light' => ThemeMode.light,
        'system' => ThemeMode.system,
        _ => ThemeMode.dark,
      },
      themeAnimationDuration: Duration.zero,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: home,
    ),
    child: home,
  );
}
