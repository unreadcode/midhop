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
import 'panel.dart';
import 'sheet.dart';

/// Where the requests come from: the programs, below each the hosts that it
/// talked to. Narrows the list to one of them.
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
  bool _searching = false;

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _fold(String app) => setState(() {
    final folded = widget.session.prefs.folded;
    folded.contains(app) ? folded.remove(app) : folded.add(app);
    widget.session.prefs.save();
  });

  void _clear() => setState(_search.clear);

  void _toggleSearch() => setState(() {
    _searching = !_searching;
    if (!_searching) _search.clear();
  });

  KeyEventResult _key(FocusNode _, KeyEvent e) {
    if (e is KeyUpEvent || e.logicalKey != LogicalKeyboardKey.escape || _search.value.composing.isValid) {
      return KeyEventResult.ignored;
    }
    if (_search.text.isNotEmpty) {
      _clear();
    } else {
      _toggleSearch();
      widget.onDone();
    }
    return KeyEventResult.handled;
  }

  /// The programs with their hosts, and the hosts of requests without a program.
  (List<Group>, List<Group>) _tree() {
    final s = widget.session, f = s.filter, wanted = _search.text.trim().toLowerCase();
    // The chosen one stays visible after the list was cleared, so that the
    // choice can be undone.
    List<Group> with_(List<Group> found, String chosen) => [
      if (chosen.isNotEmpty && !found.any((g) => g.name == chosen)) Group(chosen, 0),
      ...found,
    ];
    final loose = [
      for (final g in s.groups.hosts)
        if (g.alone || f.app.isEmpty && g.name == f.host) g,
    ];
    bool matches(Group g) => g.name.toLowerCase().contains(wanted);
    final apps = <Group>[];
    for (final a in with_(s.groups.apps, f.app)) {
      final hosts = with_(a.hosts, a.name == f.app ? f.host : '');
      final some = matches(a) ? hosts : hosts.where(matches).toList();
      if (some.isEmpty && !matches(a)) continue;
      // A search looks into closed programs, too. The chosen host always shows.
      final closed = wanted.isEmpty && s.prefs.folded.contains(a.name);
      apps.add(
        Group(
          a.name,
          a.count,
          path: a.path,
          hosts: closed ? some.where((h) => a.name == f.app && h.name == f.host).toList() : some,
        ),
      );
    }
    return (apps, with_(loose, f.app.isEmpty ? f.host : '').where(matches).toList());
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = AppLocalizations.of(context), p = Palette.of(context);
    final f = s.filter, a = RequestActions(context, s);
    final (apps, loose) = _tree();
    Widget item(String label, VoidCallback run) => MenuItemButton(onPressed: run, child: Text(label));
    // A second click takes the choice back.
    void choose(String app, String host) {
      final same = f.app == app && f.host == host;
      s.setFilter(f.copyWith(app: same ? '' : app, host: same ? '' : host));
    }

    Widget host(Group g, String app) => _Entry(
      icon: app.isEmpty ? CupertinoIcons.globe : null,
      label: g.name,
      count: g.count,
      menu: () => [
        item(t.showOnly(g.name), () => a.only(host: g.name)),
        item(t.hideAll(g.name), () => a.hide(FilterField.host, g.name)),
        const Divider(height: 9),
        item(t.dontDecrypt(hostWithoutPort(g.name)), () => unawaited(a.dontDecrypt(hostWithoutPort(g.name)))),
      ],
      selected: g.name == f.host && app == f.app,
      onTap: () => choose(app, g.name),
    );
    Widget app(Group g) => _Entry(
      image: AppIcon(g.path.isEmpty ? s.pathOf(g.name) : g.path),
      label: g.name,
      count: g.count,
      menu: () => [
        item(t.showOnly(g.name), () => a.only(app: g.name)),
        item(t.hideAll(g.name), () => a.hide(FilterField.app, g.name)),
      ],
      selected: g.name == f.app && f.host.isEmpty,
      onTap: () => choose(g.name, ''),
      // There is nothing to close while a search is on.
      open: _search.text.trim().isEmpty ? !s.prefs.folded.contains(g.name) : null,
      onFold: () => _fold(g.name),
    );
    final entries = <Widget Function()>[
      () => _Entry(
        icon: CupertinoIcons.tray,
        label: t.allRequests,
        count: s.groups.total,
        selected: f.host.isEmpty && f.app.isEmpty,
        onTap: () => s.setFilter(f.copyWith(host: '', app: '')),
      ),
      for (final g in apps) ...[() => app(g), for (final h in g.hosts) () => host(h, g.name)],
      for (final h in loose) () => host(h, ''),
    ];
    return Panel(
      head: PanelHead(
        title: t.sources,
        tools: [
          IconButton(
            tooltip: t.narrowGroups,
            style: _searching ? IconButton.styleFrom(backgroundColor: p.raised) : null,
            icon: const Icon(CupertinoIcons.search),
            onPressed: _toggleSearch,
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (_searching)
            Padding(
              padding: const EdgeInsets.fromLTRB(6, 6, 6, 2),
              child: Focus(
                canRequestFocus: false,
                skipTraversal: true,
                onKeyEvent: _key,
                child: TextField(
                  controller: _search,
                  autofocus: true,
                  onChanged: (_) => setState(() {}),
                  style: Type.body,
                  decoration: searchDecoration(
                    p,
                    hint: t.narrowGroups,
                    clearTip: t.clearFilter,
                    onClear: _search.text.isEmpty ? null : _clear,
                  ),
                ),
              ),
            ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.all(4),
              itemExtent: 26,
              itemCount: entries.length,
              itemBuilder: (_, i) => entries[i](),
            ),
          ),
          if (_search.text.trim().isNotEmpty && entries.length == 1)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(t.noMatch, style: TextStyle(color: p.faint)),
            ),
        ],
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({
    this.icon,
    this.image,
    required this.label,
    required this.count,
    required this.selected,
    required this.onTap,
    this.menu,
    this.open,
    this.onFold,
  });

  /// Without either, the entry belongs to the one above it.
  final IconData? icon;
  final Widget? image;
  final String label;
  final int count;
  final bool selected;

  /// Whether what belongs to this entry is shown, or null if that is fixed.
  final bool? open;
  final VoidCallback? onFold;

  /// Builds the items for a click with the other button.
  final List<Widget> Function()? menu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), t = AppLocalizations.of(context);
    final below = icon == null && image == null;
    final ink = selected
        ? p.onSelection
        : below
        ? p.faint
        : p.ink;
    final faint = selected ? p.faintOnSelection : p.faint;
    final entry = Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? p.selection : Colors.transparent,
        borderRadius: Sizes.innerRadius,
        child: InkWell(
          onTap: onTap,
          hoverColor: p.hover,
          borderRadius: Sizes.innerRadius,
          mouseCursor: SystemMouseCursors.basic,
          child: Padding(
            padding: const EdgeInsets.only(left: 8, right: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  child: Center(child: image ?? (icon == null ? null : Icon(icon, size: 14, color: ink))),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Row(
                    children: [
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: ink),
                        ),
                      ),
                      if (open case final open?)
                        Semantics(
                          button: true,
                          label: open ? t.fold : t.unfold,
                          child: GestureDetector(
                            behavior: HitTestBehavior.opaque,
                            onTap: onFold,
                            child: SizedBox(
                              width: 20,
                              height: 26,
                              child: Icon(
                                open ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right,
                                size: 9,
                                color: faint,
                              ),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                const SizedBox(width: 6),
                Text('$count', style: Type.small.merge(Type.figures).copyWith(color: faint)),
              ],
            ),
          ),
        ),
      ),
    );
    return menu == null ? entry : ContextMenu(items: menu!, child: entry);
  }
}
