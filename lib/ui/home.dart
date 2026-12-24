import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/format.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'breakpoint.dart';
import 'commands.dart';
import 'detail.dart';
import 'draft_pages.dart';
import 'drafts.dart';
import 'list_head.dart';
import 'memo.dart';
import 'new_request.dart';
import 'palette.dart';
import 'panel.dart';
import 'rail.dart';
import 'record_list.dart';
import 'rules.dart';
import 'settings.dart';
import 'sidebar.dart';
import 'toolbar.dart';
import 'window.dart';
import 'windows.dart';

class Home extends StatefulWidget {
  const Home({super.key, required this.session});

  final EngineSession session;

  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  bool _restoredSeen = false;
  late final StreamSubscription<String> _said;
  final _query = FocusNode(), _focus = FocusNode();

  /// What is being written outlives a restart of the engine.
  final _draftsKey = GlobalKey();
  Drafts get _drafts => Drafts.of(widget.session);

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_key);
    _said = widget.session.said.listen((text) {
      if (mounted) RequestActions(context, widget.session).say(text);
    });
    widget.session.addListener(_openHeld);
    FocusManager.instance.addListener(_keepFocus);
    Windows.instance.key.addListener(_switched);
  }

  @override
  void dispose() {
    unawaited(_said.cancel());
    HardwareKeyboard.instance.removeHandler(_key);
    widget.session.removeListener(_openHeld);
    FocusManager.instance.removeListener(_keepFocus);
    Windows.instance.key.removeListener(_switched);
    _query.dispose();
    _focus.dispose();
    widget.session.prefs.saveNow();
    _drafts.saveNow();
    super.dispose();
  }

  /// A click that leaves nothing with the focus gives it to the list, so that
  /// the arrow keys always work.
  void _keepFocus() => keepFocus(_drafts.shown ? _drafts.current?.focus ?? _focus : _focus);
  void _switched() => keepFocus(_drafts.shown ? _drafts.current?.focus ?? _focus : _focus, switched: true);

  void _toggleFilter() {
    final open = !widget.session.filtering;
    // Leaving the field first applies what was just typed.
    open ? _query.requestFocus() : _focus.requestFocus();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) widget.session.showFilter(open);
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  /// Goes back to the list. A form without conditions has no use then.
  void _leaveFilter() {
    _focus.requestFocus();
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
    if (hasKeyboard(context)) unawaited(showHeld(context, widget.session));
  }

  static const _everywhere = {
    Command.compose,
    Command.reopen,
    Command.import,
    Command.favorites,
    Command.pause,
    Command.rules,
    Command.settings,
    Command.help,
  };

  bool _key(KeyEvent e) {
    final s = widget.session, command = Command.of(e);
    // A dialog on top has the keyboard to itself.
    if (command == null || s.phase != Phase.ready || !hasKeyboard(context)) return false;
    // What acts on the captured requests needs them in sight.
    if (_drafts.shown && !_everywhere.contains(command)) return false;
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
        unawaited(newRequest(context, s));
      case Command.reopen:
        _drafts.reopen();
      case Command.import:
        _drafts.hide();
        if (hasFileDialogs) unawaited(a.import());
      case Command.resend:
        unawaited(a.resendAll(ids));
      case Command.editResend:
        if (id != null) unawaited(a.edit(id));
      case Command.favorite:
        unawaited(a.favoriteAll(ids));
      case Command.favorites:
        _drafts.showPage();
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
        Phase.ready => ListenableBuilder(listenable: _drafts, builder: (context, _) => _ready(context)),
      },
    ),
  );

  Widget _draftPages() => ApiPage(key: _draftsKey, session: widget.session, onPrefs: _prefer);

  void _prefer(VoidCallback change) => setState(() {
    change();
    widget.session.prefs.save();
  });

  Widget _alone(Widget child) => Stack(
    children: [
      if (_drafts.used)
        Positioned.fill(
          child: Offstage(child: ExcludeFocus(child: _draftPages())),
        ),
      const SizedBox(height: Sizes.toolbar, child: WindowBar()),
      child,
    ],
  );

  Widget _ready(BuildContext context) {
    final s = widget.session, t = AppLocalizations.of(context);
    final panels = LayoutBuilder(
      builder: (context, box) {
        final prefs = s.prefs, room = box.maxWidth;
        final broad = max(_narrow, room - _list - _detail - 2 * Sizes.gap);
        final sidebar = prefs.sidebar.clamp(_narrow, min(broad, 400.0)).toDouble();
        final left = room - (prefs.sources ? sidebar + Sizes.gap : 0);
        // Without a detail to show, the list has all the room. It stays the
        // same widget, so that it keeps its place when one is opened.
        final open = s.detail;
        final list = (left * prefs.share).clamp(_list, max(_list, left - _detail - Sizes.gap)).toDouble();
        return Row(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (prefs.sources) ...[
              SizedBox(
                width: sidebar,
                child: Memo(
                  on: [s.filter, s.groups, s.opened],
                  builder: () => Sidebar(session: s, onDone: _focus.requestFocus),
                ),
              ),
              Gutter(onDrag: (by) => _prefer(() => prefs.sidebar = sidebar + by)),
            ],
            SizedBox(
              width: open == null ? left : list,
              child: Panel(
                child: Column(
                  children: [
                    Memo(
                      on: [s.filter, s.conditions, s.filtering, s.filterError, s.count <= s.filter.after],
                      builder: () =>
                          ListHead(session: s, query: _query, onQueryDone: _leaveFilter, onFilter: _toggleFilter),
                    ),
                    Expanded(
                      child: RecordList(session: s, focus: _focus),
                    ),
                  ],
                ),
              ),
            ),
            if (open != null) ...[
              Gutter(onDrag: (by) => _prefer(() => prefs.share = (list + by) / left)),
              Expanded(
                child: DetailPane(session: s, id: open),
              ),
            ],
          ],
        );
      },
    );
    return Column(
      children: [
        Memo(
          on: [s.status, s.capturing, s.certificate, s.total == 0],
          builder: () => Toolbar(session: s),
        ),
        Expanded(
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Rail(session: s, onSources: () => _prefer(() => s.prefs.sources = !s.prefs.sources)),
              Expanded(
                child: Column(
                  children: [
                    if (s.status?.systemProxy == 'lost') _Notice(t.lost),
                    if (s.held.isNotEmpty)
                      _Notice(
                        t.heldNow(s.held.length),
                        action: t.reviewHeld,
                        onAction: () => unawaited(showHeld(context, s)),
                      ),
                    if (s.status case final status? when status.upstreamDown)
                      _Notice(
                        t.upstreamDown(status.upstream.replaceFirst('http://', '')),
                        action: t.goDirect,
                        onAction: () => unawaited(s.client?.goDirect().catchError((Object _) {})),
                      ),
                    if (s.status case final status? when status.restored > 0 && !_restoredSeen)
                      _Notice(
                        t.restored(status.restored),
                        action: t.close,
                        onAction: () => setState(() => _restoredSeen = true),
                      ),
                    Expanded(
                      child: Pages(
                        index: _drafts.shown ? 1 : 0,
                        children: [panels, _drafts.used ? _draftPages() : const SizedBox()],
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: Sizes.gap),
            ],
          ),
        ),
        _Footer(session: s),
      ],
    );
  }
}

/// The least widths of the panels.
const _narrow = 160.0, _list = 290.0, _detail = 320.0;

/// What the list shows, and what can be done with the chosen requests.
class _Footer extends StatelessWidget {
  const _Footer({required this.session});

  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context), ids = s.picked;
    Widget action(String label, VoidCallback run) => Padding(
      padding: const EdgeInsets.only(left: 6),
      child: TextButton(
        style: ButtonStyle(
          backgroundColor: WidgetStatePropertyAll(p.sheet),
          textStyle: WidgetStatePropertyAll(Theme.of(context).textTheme.bodyMedium!.merge(Type.small)),
          padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 8)),
          minimumSize: const WidgetStatePropertyAll(Size(0, 20)),
          maximumSize: const WidgetStatePropertyAll(Size(double.infinity, 20)),
        ),
        onPressed: run,
        child: Text(label),
      ),
    );
    // Marked requests are listed even if they were cleared.
    final all = s.count - s.filter.after;
    final text = Type.small.merge(Type.figures).copyWith(color: p.ink);
    return Container(
      height: Sizes.footer,
      padding: const EdgeInsets.only(left: Sizes.rail + 4, right: 14),
      child: Row(
        children: [
          Expanded(
            child: Row(
              children: [
                Flexible(
                  child: Text(
                    [
                      if (ids.length > 1)
                        t.chosenCount(ids.length, s.total)
                      else if (s.filter.isActive && !s.filter.marked && all >= s.total)
                        t.shownOf(s.total, all)
                      else
                        t.requestCount(s.total),
                      if (s.searching) t.searching,
                      if (s.status?.paused ?? false) t.pausedNow,
                    ].join('   '),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: text,
                  ),
                ),
                if (ids.length == 2) action(t.compare, () => unawaited(RequestActions(context, s).compare(ids))),
                if (ids.length > 1 && hasFileDialogs)
                  action(t.exportChosen, () => unawaited(RequestActions(context, s).export(ids))),
              ],
            ),
          ),
          if (s.groups.bytes > 0) Text(t.receivedAll(formatSize(s.groups.bytes)), style: text),
        ],
      ),
    );
  }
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
      margin: const EdgeInsets.only(bottom: Sizes.gap),
      padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
      constraints: const BoxConstraints(minHeight: Sizes.head),
      decoration: BoxDecoration(
        color: Color.alphaBlend(p.warning.withValues(alpha: .14), p.sheet),
        borderRadius: Sizes.panel,
      ),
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
      StopReason.missing => t.engineMissing('go -C engine build -o ../bin/midhop ./cmd/midhop'),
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
