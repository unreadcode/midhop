import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/condition.dart';
import '../engine/format.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'actions.dart';
import 'app_icon.dart';
import 'context_menu.dart';
import 'palette.dart';
import 'sheet.dart';
import 'window.dart';

/// Narrows the list to one program, one host or both.
class Sidebar extends StatefulWidget {
  const Sidebar({super.key, required this.session, required this.onDone});

  final EngineSession session;

  /// The user is done with the search field and wants to go to the list.
  final VoidCallback onDone;

  @override
  State<Sidebar> createState() => _SidebarState();
}

class _SidebarState extends State<Sidebar> {
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _fold(String group) => setState(() {
    final folded = widget.session.prefs.folded;
    folded.contains(group) ? folded.remove(group) : folded.add(group);
    widget.session.prefs.save();
  });

  void _clear() => setState(_search.clear);

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.escape || _search.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    _search.text.isEmpty ? widget.onDone() : _clear();
    return KeyEventResult.handled;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = AppLocalizations.of(context), p = Palette.of(context);
    final f = s.filter;
    // The chosen one stays visible after the list was cleared, so that the
    // choice can be undone.
    List<Group> entries(List<Group> found, String chosen) => [
      if (chosen.isNotEmpty && !found.any((g) => g.name == chosen)) Group(chosen, 0),
      ...found,
    ];
    final apps = entries(s.groups.apps, f.app), hosts = entries(s.groups.hosts, f.host);
    final wanted = _search.text.trim().toLowerCase();
    // A search looks into closed groups, too. The chosen one always shows.
    List<Group> shown(String group, List<Group> all, String chosen) => wanted.isNotEmpty
        ? [
            for (final g in all)
              if (g.name.toLowerCase().contains(wanted)) g,
          ]
        : s.prefs.folded.contains(group)
        ? [
            for (final g in all)
              if (g.name == chosen) g,
          ]
        : all;
    // A second click takes the choice back.
    final a = RequestActions(context, s);
    Widget item(String label, VoidCallback run) => MenuItemButton(onPressed: run, child: Text(label));
    Widget sign(IconData icon) => Icon(icon, size: 14, color: p.faint);
    Widget app(Group g) => _Entry(
      icon: AppIcon(g.path.isEmpty ? s.pathOf(g.name) : g.path),
      label: g.name,
      count: g.count,
      menu: () => [
        item(t.showOnly(g.name), () => a.only(app: g.name)),
        item(t.hideAll(g.name), () => a.hide(FilterField.app, g.name)),
      ],
      selected: g.name == f.app,
      onTap: () => s.setFilter(f.copyWith(app: g.name == f.app ? '' : g.name)),
    );
    Widget host(Group g) => _Entry(
      icon: sign(CupertinoIcons.globe),
      label: g.name,
      count: g.count,
      menu: () => [
        item(t.showOnly(g.name), () => a.only(host: g.name)),
        item(t.hideAll(g.name), () => a.hide(FilterField.host, g.name)),
        const Divider(height: 9),
        item(t.dontDecrypt(hostWithoutPort(g.name)), () => unawaited(a.dontDecrypt(hostWithoutPort(g.name)))),
      ],
      selected: g.name == f.host,
      onTap: () => s.setFilter(f.copyWith(host: g.name == f.host ? '' : g.name)),
    );
    final groups = [
      ('apps', t.apps, apps, shown('apps', apps, f.app), app),
      ('hosts', t.hosts, hosts, shown('hosts', hosts, f.host), host),
    ];
    return Container(
      color: p.chrome,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Room for the traffic lights.
          if (drawsTitleBar) const SizedBox(height: Sizes.toolbar, child: WindowBar()),
          Padding(
            padding: EdgeInsets.fromLTRB(10, drawsTitleBar ? 0 : 12, 10, 0),
            child: Column(
              children: [
                _Entry(
                  icon: sign(CupertinoIcons.tray),
                  label: t.allRequests,
                  count: f.marked ? null : s.groups.total,
                  selected: f.host.isEmpty && f.app.isEmpty && !f.marked,
                  onTap: () => s.setFilter(f.copyWith(host: '', app: '', marked: false)),
                ),
                if (s.groups.marked > 0 || f.marked)
                  _Entry(
                    icon: sign(CupertinoIcons.bookmark),
                    label: t.markedOnes,
                    count: s.groups.marked,
                    selected: f.marked,
                    onTap: () => s.setFilter(f.copyWith(marked: !f.marked)),
                  ),
              ],
            ),
          ),
          Expanded(
            child: CustomScrollView(
              slivers: [
                for (final (group, title, all, list, entry) in groups)
                  if (wanted.isEmpty ? all.isNotEmpty : list.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: _Heading(
                        title,
                        count: all.length,
                        // There is nothing to close while a search is on.
                        open: wanted.isNotEmpty ? null : !s.prefs.folded.contains(group),
                        onTap: () => _fold(group),
                      ),
                    ),
                    SliverPadding(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      sliver: SliverFixedExtentList.builder(
                        itemExtent: Sizes.control,
                        itemCount: list.length,
                        itemBuilder: (_, i) => entry(list[i]),
                      ),
                    ),
                  ],
                if (wanted.isNotEmpty && groups.every((g) => g.$4.isEmpty))
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(20, 16, 20, 0),
                      child: Text(t.noMatch, style: TextStyle(color: p.faint)),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(10),
            child: Focus(
              canRequestFocus: false,
              skipTraversal: true,
              onKeyEvent: _key,
              child: TextField(
                controller: _search,
                onChanged: (_) => setState(() {}),
                style: Type.body,
                decoration: searchDecoration(
                  p,
                  hint: t.narrowGroups,
                  fill: p.sheet,
                  clearTip: t.clearFilter,
                  onClear: _search.text.isEmpty ? null : _clear,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Names a group, and opens or closes it.
class _Heading extends StatelessWidget {
  const _Heading(this.title, {required this.count, required this.open, required this.onTap});

  final String title;
  final int count;

  /// Null if it cannot be closed now.
  final bool? open;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), style = Type.caption.merge(Type.strong).copyWith(color: p.faint);
    return Padding(
      padding: const EdgeInsets.fromLTRB(10, 8, 10, 2),
      child: Semantics(
        button: open != null,
        expanded: open,
        child: Material(
          type: MaterialType.transparency,
          child: InkWell(
            onTap: open == null ? null : onTap,
            hoverColor: p.hover,
            borderRadius: Sizes.radius,
            mouseCursor: SystemMouseCursors.basic,
            child: SizedBox(
              height: 24,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis, style: style),
                    ),
                    if (open == false) Text('$count', style: style.merge(Type.figures)),
                    if (open != null) ...[
                      const SizedBox(width: 6),
                      Icon(
                        open! ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right,
                        size: 10,
                        color: p.faint,
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    required this.icon,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.menu,
  });

  final Widget icon;
  final String label;
  final int? count;
  final bool selected;

  /// Builds the items for a click with the other button.
  final List<Widget> Function()? menu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final entry = Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? p.selection : Colors.transparent,
        borderRadius: Sizes.radius,
        child: InkWell(
          onTap: onTap,
          hoverColor: p.hover,
          borderRadius: Sizes.radius,
          mouseCursor: SystemMouseCursors.basic,
          child: SizedBox(
            height: Sizes.control,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  SizedBox(width: 16, child: Center(child: icon)),
                  const SizedBox(width: 8),
                  Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  Text(count == null ? '' : '$count', style: Type.small.merge(Type.figures).copyWith(color: p.faint)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    return menu == null ? entry : ContextMenu(items: menu!, child: entry);
  }
}
