import 'dart:async';
import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/gestures.dart' show kDoubleTapTimeout;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'compose.dart';
import 'context_menu.dart';
import 'drafts.dart';
import 'favorites.dart';
import 'library_pane.dart';
import 'new_request.dart';
import 'palette.dart';
import 'panel.dart';

/// Shows one of several pages. The others keep their state, but take no part.
class Pages extends StatelessWidget {
  const Pages({super.key, required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      for (final (i, child) in children.indexed)
        // An IndexedStack wraps these without their keys, and so would make all
        // pages anew that come after one that is closed.
        Offstage(
          key: child.key == null ? null : ValueKey(child.key),
          offstage: i != index,
          child: ExcludeFocus(
            excluding: i != index,
            child: TickerMode(enabled: i == index, child: child),
          ),
        ),
    ],
  );
}

/// The kept requests, and next to them those that are being written.
class ApiPage extends StatelessWidget {
  const ApiPage({super.key, required this.session, required this.onPrefs});

  final EngineSession session;

  /// Changes a preference, and shows it.
  final void Function(VoidCallback) onPrefs;

  static const _least = 180.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final prefs = session.prefs;
      final width = prefs.sidebar.clamp(_least, max(_least, min(400.0, box.maxWidth - 520))).toDouble();
      return Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SizedBox(
            width: width,
            child: LibraryPane(session: session),
          ),
          Gutter(onDrag: (by) => onPrefs(() => prefs.sidebar = width + by)),
          Expanded(child: DraftPages(session: session)),
        ],
      );
    },
  );
}

/// The requests that are being written, each behind a tab.
class DraftPages extends StatelessWidget {
  const DraftPages({super.key, required this.session});

  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final drafts = Drafts.of(session), t = AppLocalizations.of(context);
    return ListenableBuilder(
      listenable: drafts,
      builder: (context, _) => Panel(
        head: PanelHead(
          start: Row(
            children: [
              for (final d in drafts.list)
                _Tab(
                  key: ObjectKey(d),
                  session: session,
                  draft: d,
                  on: d == drafts.current,
                  onTap: () => drafts.show(d),
                  onClose: () => drafts.close(d),
                ),
              IconButton(
                tooltip: '${t.compose}  ${Command.compose.keys}',
                icon: const Icon(CupertinoIcons.plus, size: 13),
                onPressed: () => unawaited(newRequest(context, session)),
              ),
            ],
          ),
        ),
        child: drafts.current == null
            ? const SizedBox()
            : Pages(
                index: drafts.list.indexOf(drafts.current!),
                children: [for (final d in drafts.list) ComposePage(key: ObjectKey(d), session: session, draft: d)],
              ),
      ),
    );
  }
}

class _Tab extends StatefulWidget {
  const _Tab({
    super.key,
    required this.session,
    required this.draft,
    required this.on,
    required this.onTap,
    required this.onClose,
  });

  final EngineSession session;
  final RequestDraft draft;
  final bool on;
  final VoidCallback onTap, onClose;

  @override
  State<_Tab> createState() => _TabState();
}

class _TabState extends State<_Tab> {
  final _name = TextEditingController(), _focus = FocusNode();
  final _sinceTap = Stopwatch();
  bool _naming = false;

  @override
  void initState() {
    super.initState();
    _focus.addListener(_left);
  }

  @override
  void dispose() {
    _focus.dispose();
    _name.dispose();
    super.dispose();
  }

  /// A handler for double clicks would hold back every single one.
  void _tap() {
    final twice = _sinceTap.isRunning && _sinceTap.elapsed < kDoubleTapTimeout;
    _sinceTap
      ..reset()
      ..start();
    twice ? _start() : widget.onTap();
  }

  void _start() {
    if (_naming) return;
    widget.onTap();
    _name.text = widget.draft.title;
    _name.selection = TextSelection(baseOffset: 0, extentOffset: _name.text.length);
    setState(() => _naming = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _focus.requestFocus();
    });
  }

  /// Clicking elsewhere keeps the name.
  void _left() {
    if (!_focus.hasFocus && _naming) unawaited(_done());
  }

  void _stop() {
    setState(() => _naming = false);
    widget.draft.focus.requestFocus();
  }

  Future<void> _done() async {
    if (!_naming) return;
    final t = AppLocalizations.of(context), draft = widget.draft, name = _name.text;
    _stop();
    if (name.trim() == draft.title) return;
    try {
      if ((draft.source, draft.saved) case (final source?, final saved?)) {
        await renameKept(widget.session, source, saved, name);
      } else {
        draft.rename(name);
      }
    } on Exception catch (e) {
      final problem = favoriteProblem(t, e);
      if (problem == null) rethrow;
      widget.session.say(problem);
    }
  }

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is! KeyDownEvent || e.logicalKey != LogicalKeyboardKey.escape || _name.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    _stop();
    return KeyEventResult.handled;
  }

  Widget _title(AppLocalizations t, Palette p) {
    if (!_naming) {
      return ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 170),
        child: Text(
          widget.draft.title.isEmpty ? t.compose : widget.draft.title,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: TextStyle(color: widget.on ? p.ink : p.faint),
        ),
      );
    }
    return SizedBox(
      width: 170,
      child: Focus(
        canRequestFocus: false,
        skipTraversal: true,
        onKeyEvent: _key,
        child: TextField(
          controller: _name,
          focusNode: _focus,
          style: Type.body.copyWith(color: p.ink),
          onSubmitted: (_) => unawaited(_done()),
          decoration: InputDecoration.collapsed(
            hintText: t.favoriteName,
            hintStyle: TextStyle(color: p.faint),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.draft,
    builder: (context, _) {
      final t = AppLocalizations.of(context), p = Palette.of(context), draft = widget.draft;
      final tab = Semantics(
        selected: widget.on,
        button: true,
        child: Material(
          color: widget.on ? p.raised : Colors.transparent,
          borderRadius: Sizes.innerRadius,
          child: InkWell(
            onTap: _naming ? null : _tap,
            hoverColor: p.hover,
            borderRadius: Sizes.innerRadius,
            mouseCursor: SystemMouseCursors.basic,
            child: SizedBox(
              height: Sizes.tab,
              child: Padding(
                padding: const EdgeInsets.only(left: 9, right: 1),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(draft.method, style: Type.tag.copyWith(color: (p.methods[draft.method] ?? p.otherMethod).$2)),
                    const SizedBox(width: 6),
                    _title(t, p),
                    if (draft.changed)
                      Tooltip(
                        message: t.unsaved,
                        child: Container(
                          width: 6,
                          height: 6,
                          margin: const EdgeInsets.only(left: 7),
                          decoration: BoxDecoration(color: p.warning, shape: BoxShape.circle),
                        ),
                      ),
                    IconButton(
                      tooltip: t.close,
                      icon: Icon(CupertinoIcons.xmark, size: 10, color: p.faint),
                      onPressed: widget.onClose,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
      return Padding(
        padding: const EdgeInsets.only(right: 3),
        child: ContextMenu(
          items: () => [
            MenuItemButton(onPressed: _start, child: Text(t.renameThis)),
            MenuItemButton(onPressed: widget.onClose, child: Text(t.close)),
            if (Drafts.of(widget.session).canReopen)
              MenuItemButton(onPressed: Drafts.of(widget.session).reopen, child: Text(t.reopenTab)),
          ],
          child: tab,
        ),
      );
    },
  );
}
