import 'dart:math';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'compose.dart';
import 'drafts.dart';
import 'library_pane.dart';
import 'palette.dart';
import 'panel.dart';

/// Shows one of several pages. The others keep their state, but take no part.
class Pages extends StatelessWidget {
  const Pages({super.key, required this.index, required this.children});

  final int index;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => IndexedStack(
    index: index,
    sizing: StackFit.expand,
    children: [
      for (final (i, child) in children.indexed)
        ExcludeFocus(
          key: child.key == null ? null : ValueKey(child.key),
          excluding: i != index,
          child: TickerMode(enabled: i == index, child: child),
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
                  draft: d,
                  on: d == drafts.current,
                  onTap: () => drafts.show(d),
                  onClose: () => drafts.close(d),
                ),
              IconButton(
                tooltip: '${t.compose}  ${Command.compose.keys}',
                icon: const Icon(CupertinoIcons.plus, size: 13),
                onPressed: () => compose(session),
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

class _Tab extends StatelessWidget {
  const _Tab({super.key, required this.draft, required this.on, required this.onTap, required this.onClose});

  final RequestDraft draft;
  final bool on;
  final VoidCallback onTap, onClose;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: draft,
    builder: (context, _) {
      final t = AppLocalizations.of(context), p = Palette.of(context);
      final title = draft.title.isEmpty ? t.compose : draft.title;
      return Padding(
        padding: const EdgeInsets.only(right: 3),
        child: Semantics(
          selected: on,
          button: true,
          child: Material(
            color: on ? p.raised : Colors.transparent,
            borderRadius: Sizes.innerRadius,
            child: InkWell(
              onTap: onTap,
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
                      Text(
                        draft.method,
                        style: Type.tag.copyWith(color: (p.methods[draft.method] ?? p.otherMethod).$2),
                      ),
                      const SizedBox(width: 6),
                      ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 170),
                        child: Text(
                          title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: on ? p.ink : p.faint),
                        ),
                      ),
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
                        onPressed: onClose,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
