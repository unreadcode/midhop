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

/// Where the requests come from and go to: the programs, and the hosts. Narrows
/// the list to one of them.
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

  /// The names of the two groups in [Prefs.folded].
  static const _apps = 'apps', _hosts = 'hosts';

  void _fold(String group) => setState(() {
    final folded = widget.session.prefs.folded;
    folded.contains(group) ? folded.remove(group) : folded.add(group);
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

  /// What to show of a group. The chosen one always shows, also after the list
  /// was cleared, so that the choice can be undone. A search opens the group.
  List<Group> _shown(String group, List<Group> found, String chosen) {
    final wanted = _search.text.trim().toLowerCase();
    final all = [if (chosen.isNotEmpty && !found.any((g) => g.name == chosen)) Group(chosen, 0), ...found];
    if (wanted.isNotEmpty) return all.where((g) => g.name.toLowerCase().contains(wanted)).toList();
    return widget.session.prefs.folded.contains(group) ? all.where((g) => g.name == chosen).toList() : all;
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, t = AppLocalizations.of(context), p = Palette.of(context);
    final f = s.filter, a = RequestActions(context, s);
    final searching = _search.text.trim().isNotEmpty;
    final apps = _shown(_apps, s.groups.apps, f.app), hosts = _shown(_hosts, s.groups.hosts, f.host);
    Widget item(String label, VoidCallback run) => MenuItemButton(onPressed: run, child: Text(label));
    // A second click takes the choice back.
    void choose({String app = '', String host = ''}) {
      final same = f.app == app && f.host == host;
      s.setFilter(f.copyWith(app: same ? '' : app, host: same ? '' : host));
    }

    Widget host(Group g) => _Entry(
      icon: CupertinoIcons.cloud,
      indent: 6,
      label: g.name,
      count: g.count,
      menu: () => [
        item(t.showOnly(g.name), () => a.only(host: g.name, app: '')),
        item(t.hideAll(g.name), () => a.hide(FilterField.host, g.name)),
        const Divider(height: 9),
        item(t.dontDecrypt(hostWithoutPort(g.name)), () => unawaited(a.dontDecrypt(hostWithoutPort(g.name)))),
      ],
      selected: g.name == f.host,
      onTap: () => choose(host: g.name),
    );
    Widget app(Group g) => _Entry(
      image: AppIcon(g.path.isEmpty ? s.pathOf(g.name) : g.path),
      indent: 6,
      label: g.name,
      count: g.count,
      menu: () => [
        item(t.showOnly(g.name), () => a.only(app: g.name, host: '')),
        item(t.hideAll(g.name), () => a.hide(FilterField.app, g.name)),
      ],
      selected: g.name == f.app,
      onTap: () => choose(app: g.name),
    );
    // There is nothing to close while a search is on.
    Widget head(String group, String name) =>
        _Head(name, open: searching || !s.prefs.folded.contains(group), onTap: searching ? null : () => _fold(group));
    final entries = <Widget Function()>[
      () => _Entry(
        icon: CupertinoIcons.tray,
        label: t.allRequests,
        count: s.groups.total,
        selected: f.host.isEmpty && f.app.isEmpty,
        onTap: () => s.setFilter(f.copyWith(host: '', app: '')),
      ),
      if (!searching || apps.isNotEmpty) () => head(_apps, t.fieldApp),
      for (final g in apps) () => app(g),
      if (!searching || hosts.isNotEmpty) () => head(_hosts, t.fieldHost),
      for (final g in hosts) () => host(g),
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
          if (searching && entries.length == 1)
            Padding(
              padding: const EdgeInsets.all(12),
              child: Text(t.noMatch, style: TextStyle(color: p.faint)),
            ),
        ],
      ),
    );
  }
}

/// The title of a group. A click shows or hides what is in it.
class _Head extends StatelessWidget {
  const _Head(this.name, {required this.open, required this.onTap});

  final String name;
  final bool open;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      button: onTap != null,
      expanded: open,
      child: InkWell(
        onTap: onTap,
        hoverColor: p.hover,
        borderRadius: Sizes.innerRadius,
        mouseCursor: SystemMouseCursors.basic,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis, style: Type.strong),
              ),
              if (onTap != null)
                Icon(open ? CupertinoIcons.chevron_down : CupertinoIcons.chevron_right, size: 11, color: p.faint),
            ],
          ),
        ),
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
    this.indent = 0,
  });

  final IconData? icon;
  final Widget? image;
  final String label;
  final int count;
  final bool selected;

  /// How far it is set in below the title of its group.
  final double indent;

  /// Builds the items for a click with the other button.
  final List<Widget> Function()? menu;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), ink = selected ? p.onSelection : p.ink;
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
            padding: EdgeInsets.only(left: 8 + indent, right: 8),
            child: Row(
              children: [
                SizedBox(
                  width: 16,
                  child: Center(child: image ?? Icon(icon, size: 14, color: ink)),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: ink),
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
