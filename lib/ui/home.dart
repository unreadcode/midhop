import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'breakpoint.dart';
import 'commands.dart';
import 'compose.dart';
import 'detail.dart';
import 'memo.dart';
import 'palette.dart';
import 'record_list.dart';
import 'rules.dart';
import 'settings.dart';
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
  bool _restoredSeen = false;
  final _query = FocusNode(), _list = FocusNode();

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    widget.session.addListener(_openHeld);
    FocusManager.instance.addListener(_keepFocus);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_key);
    widget.session.removeListener(_openHeld);
    FocusManager.instance.removeListener(_keepFocus);
    _query.dispose();
    _list.dispose();
    widget.session.prefs.saveNow();
    super.dispose();
  }

  /// A click that leaves nothing with the focus gives it to the list, so that
  /// the arrow keys always work.
  void _keepFocus() {
    if (!mounted || FocusManager.instance.primaryFocus is! FocusScopeNode) return;
    if ((ModalRoute.of(context)?.isCurrent ?? true) && _list.context != null) _list.requestFocus();
  }

  void _toggleFilter() {
    final open = !widget.session.filtering;
    // Leaving the field first applies what was just typed.
    open ? _query.requestFocus() : _list.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.session.showFilter(open);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Goes back to the list. A form without conditions has no use then.
  void _leaveFilter() {
    _list.requestFocus();
    if (widget.session.conditions.every((c) => c.isBlank)) widget.session.showFilter(false);
  }

  int _seenHeld = 0;

  /// Opens a message that has just been stopped, unless another dialog is
  /// open. If the user closes it, the notice stays.
  void _openHeld() {
    final last = widget.session.held.lastOrNull?.id ?? 0;
    if (widget.session.phase != Phase.ready) _seenHeld = 0; // IDs start over
    if (last <= _seenHeld || !mounted) return;
    _seenHeld = last;
    if (ModalRoute.of(context)?.isCurrent ?? true) unawaited(showHeld(context, widget.session));
  }

  bool _key(KeyEvent e) {
    final s = widget.session, command = Command.of(e);
    // A dialog on top has the keyboard to itself.
    if (command == null || s.phase != Phase.ready || !(ModalRoute.of(context)?.isCurrent ?? true)) return false;
    final ids = s.picked, id = s.selected, a = RequestActions(context, s);
    switch (command) {
      case Command.filter:
        s.showFilter(true);
        _query.requestFocus();
        WidgetsBinding.instance.addPostFrameCallback((_) {
          final field = _query.context;
          if (field != null) Actions.maybeInvoke(field, const SelectAllTextIntent(SelectionChangedCause.keyboard));
        });
      case Command.compose:
        unawaited(compose(context, s));
      case Command.resend:
        unawaited(a.resendAll(ids));
      case Command.editResend:
        if (id != null) unawaited(a.edit(id));
      case Command.copyCurl:
        if (id != null) unawaited(a.copyCurl(id));
      case Command.mark:
        // Marks all, or none if they all are.
        final loaded = s.loaded;
        unawaited(a.mark(ids, ids.any((id) => !(loaded[id]?.marked ?? false))));
      case Command.compare:
        unawaited(a.compare(ids));
      case Command.pause:
        unawaited(a.pause());
      case Command.clear:
        s.clear();
      case Command.rules:
        unawaited(showRules(context, s));
      case Command.settings:
        unawaited(showSettings(context, s));
      case Command.help:
        unawaited(showShortcuts(context));
      // These depend on where the focus is.
      case Command.findInBody || Command.copyUrl || Command.selectAll:
        return false;
    }
    return true;
  }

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
    final s = widget.session, p = Palette.of(context), t = AppLocalizations.of(context);
    final main = ColoredBox(
      color: p.sheet,
      child: Column(
        children: [
          Memo(
            on: [
              s.filter,
              s.conditions,
              s.filtering,
              s.filterError,
              s.status,
              s.capturing,
              s.certificate,
              s.total == 0,
              s.count <= s.filter.after,
            ],
            builder: () => Toolbar(session: s, query: _query, onQueryDone: _leaveFilter, onFilter: _toggleFilter),
          ),
          if (s.status?.systemProxy == 'lost') _Notice(t.lost),
          if (s.held.isNotEmpty)
            _Notice(t.heldNow(s.held.length), action: t.reviewHeld, onAction: () => unawaited(showHeld(context, s))),
          if (s.status case final status? when status.upstreamDown)
            _Notice(
              t.upstreamDown(status.upstream.replaceFirst('http://', '')),
              action: t.goDirect,
              onAction: () => unawaited(s.client?.goDirect().catchError((Object _) {})),
            ),
          if (s.status case final status? when status.restored > 0 && !_restoredSeen)
            _Notice(t.restored(status.restored), action: t.close, onAction: () => setState(() => _restoredSeen = true)),
          Expanded(
            child: LayoutBuilder(
              builder: (context, box) {
                final open = s.selected != null;
                final width = (box.maxWidth * s.prefs.detail).clamp(
                  min<double>(320, box.maxWidth / 2),
                  max<double>(box.maxWidth - 320, box.maxWidth / 2),
                );
                final row = Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(
                      child: RecordList(session: s, focus: _list),
                    ),
                    if (open) ...[
                      Container(width: 1, color: p.line),
                      SizedBox(
                        width: width,
                        child: DetailPane(session: s, id: s.selected!),
                      ),
                    ],
                  ],
                );
                return Stack(
                  fit: StackFit.expand,
                  children: [
                    row,
                    if (open)
                      _Handle(
                        right: width - 3,
                        onDrag: (by) => setState(() {
                          s.prefs
                            ..detail = (s.prefs.detail - by / box.maxWidth).clamp(.2, .8)
                            ..save();
                        }),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
    // The list and the detail need 320 each.
    final broad = (MediaQuery.sizeOf(context).width - 641).clamp(_narrow, _broad);
    final sidebar = s.prefs.sidebar.clamp(_narrow, broad);
    return Stack(
      fit: StackFit.expand,
      children: [
        Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            SizedBox(
              width: sidebar,
              child: Memo(
                on: [s.filter, s.groups],
                builder: () => Sidebar(session: s, onDone: _list.requestFocus),
              ),
            ),
            Container(width: 1, color: p.line),
            Expanded(child: main),
          ],
        ),
        _Handle(
          left: sidebar - 3,
          onDrag: (by) => setState(() {
            s.prefs
              ..sidebar = (min(s.prefs.sidebar, broad) + by).clamp(_narrow, broad)
              ..save();
          }),
        ),
      ],
    );
  }
}

// For the sidebar. The traffic lights need some room.
const _narrow = 180.0, _broad = 400.0;

/// Where the line between two panes can be grabbed, which is wider than the
/// line itself.
class _Handle extends StatelessWidget {
  const _Handle({this.left, this.right, required this.onDrag});

  final double? left, right;
  final ValueChanged<double> onDrag;

  @override
  Widget build(BuildContext context) => Positioned(
    left: left,
    right: right,
    top: 0,
    bottom: 0,
    width: 7,
    child: MouseRegion(
      cursor: SystemMouseCursors.resizeColumn,
      child: GestureDetector(behavior: HitTestBehavior.opaque, onHorizontalDragUpdate: (d) => onDrag(d.delta.dx)),
    ),
  );
}

class _Notice extends StatelessWidget {
  const _Notice(this.text, {this.action = '', this.onAction});
  final String text, action;
  final VoidCallback? onAction;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
      constraints: const BoxConstraints(minHeight: 36),
      decoration: BoxDecoration(color: p.warning.withValues(alpha: .12), borderRadius: Sizes.radius),
      child: Row(
        children: [
          Icon(CupertinoIcons.exclamationmark_triangle, size: 14, color: p.warning),
          const SizedBox(width: 8),
          // Two lines are enough for every notice at the smallest width.
          Expanded(child: Text(text, maxLines: 2, overflow: TextOverflow.ellipsis)),
          if (action.isNotEmpty) TextButton(onPressed: onAction, child: Text(action)),
        ],
      ),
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
