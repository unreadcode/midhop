import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'detail.dart';
import 'palette.dart';
import 'record_list.dart';
import 'sidebar.dart';
import 'toolbar.dart';
import 'window.dart';

class Home extends StatefulWidget {
  const Home({super.key, required this.session});

  final EngineSession session;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  double _share = .42; // of the width, for the detail

  @override
  Widget build(BuildContext context) => Scaffold(
    body: ListenableBuilder(
      listenable: widget.session,
      builder: (context, _) => switch (widget.session.phase) {
        Phase.starting => _alone(Center(child: Text(AppLocalizations.of(context).starting))),
        Phase.stopped => _alone(_Stopped(session: widget.session)),
        Phase.ready => _ready(context),
      },
    ),
  );

  Widget _alone(Widget child) => Stack(
    children: [
      const SizedBox(height: Sizes.toolbar, child: WindowBar()),
      child,
    ],
  );

  Widget _ready(BuildContext context) {
    final s = widget.session, p = Palette.of(context);
    final main = Column(
      children: [
        Toolbar(session: s),
        if (s.status?.systemProxy == 'lost') _Notice(AppLocalizations.of(context).lost),
        Expanded(
          child: LayoutBuilder(
            builder: (context, box) {
              final open = s.selected != null;
              final width = (box.maxWidth * _share).clamp(320.0, box.maxWidth - 320);
              return Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: RecordList(session: s)),
                  if (open) ...[
                    MouseRegion(
                      cursor: SystemMouseCursors.resizeColumn,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onHorizontalDragUpdate: (d) =>
                            setState(() => _share = ((width - d.delta.dx) / box.maxWidth).clamp(.2, .8)),
                        child: Container(
                          width: 7,
                          color: p.sheet,
                          alignment: Alignment.centerRight,
                          child: Container(width: 1, color: p.line),
                        ),
                      ),
                    ),
                    SizedBox(
                      width: width,
                      child: DetailPane(session: s, id: s.selected!),
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Sidebar(session: s),
        Expanded(child: main),
      ],
    );
  }
}

class _Notice extends StatelessWidget {
  const _Notice(this.text);
  final String text;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
      decoration: BoxDecoration(
        color: p.sheet,
        border: Border(
          left: BorderSide(color: p.warning, width: 4),
          bottom: BorderSide(color: p.line),
        ),
      ),
      child: Text(text),
    );
  }
}

class _Stopped extends StatelessWidget {
  const _Stopped({required this.session});
  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    final why = switch (session.reason) {
      StopReason.missing => t.engineMissing('go -C engine build -o ../bin/shunt ./cmd/shunt'),
      StopReason.otherVersion => t.engineOther,
      StopReason.crashed => t.engineCrashed,
      StopReason.silent when session.message.isEmpty => t.engineSilent,
      _ => session.message,
    };
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 520),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(t.stoppedTitle, style: Type.heading),
            const SizedBox(height: 8),
            SelectableText(why, style: TextStyle(color: Palette.of(context).faint)),
            const SizedBox(height: 16),
            FilledButton(onPressed: session.connect, child: Text(t.startEngine)),
          ],
        ),
      ),
    );
  }
}
