import 'package:flutter/material.dart';

import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'capture_switch.dart';
import 'palette.dart';
import 'window.dart';

/// Narrows the list to one program, one host or both.
class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.session});

  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context);
    final f = s.filter;
    // The chosen one stays visible after the list was cleared, so that the
    // choice can be undone.
    List<Group> entries(List<Group> found, String chosen) => [
      if (chosen.isNotEmpty && !found.any((g) => g.name == chosen)) Group(chosen, 0),
      ...found,
    ];
    final apps = entries(s.groups.apps, f.app), hosts = entries(s.groups.hosts, f.host);
    Widget heading(String text) => Container(
      padding: const EdgeInsets.fromLTRB(10, 0, 10, 5),
      alignment: Alignment.bottomLeft,
      child: Text(text, style: Type.caption.merge(Type.strong).copyWith(color: p.faint)),
    );
    // A second click takes the choice back.
    Widget app(Group g) => _Entry(
      label: g.name,
      count: g.count,
      selected: g.name == f.app,
      onTap: () => s.setFilter(f.copyWith(app: g.name == f.app ? '' : g.name)),
    );
    Widget host(Group g) => _Entry(
      label: g.name,
      count: g.count,
      selected: g.name == f.host,
      onTap: () => s.setFilter(f.copyWith(host: g.name == f.host ? '' : g.name)),
    );
    return Container(
      width: Sizes.sidebar,
      decoration: BoxDecoration(
        border: Border(right: BorderSide(color: p.line)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          // Room for the traffic lights.
          if (drawsTitleBar) const SizedBox(height: Sizes.toolbar, child: WindowBar()),
          Padding(
            padding: EdgeInsets.fromLTRB(10, drawsTitleBar ? 0 : 12, 10, 0),
            child: _Entry(
              label: t.allRequests,
              count: s.groups.total,
              selected: f.host.isEmpty && f.app.isEmpty,
              onTap: () => s.setFilter(f.copyWith(host: '', app: '')),
            ),
          ),
          Expanded(
            child: CustomScrollView(
              slivers: [
                for (final (title, list, entry) in [(t.apps, apps, app), (t.hosts, hosts, host)])
                  if (list.isNotEmpty) ...[
                    SliverToBoxAdapter(
                      child: SizedBox(
                        height: 34,
                        child: Padding(padding: const EdgeInsets.symmetric(horizontal: 10), child: heading(title)),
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
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(14, 10, 10, 12),
            decoration: BoxDecoration(
              border: Border(top: BorderSide(color: p.line)),
            ),
            child: CaptureSwitch(session: s),
          ),
        ],
      ),
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry({required this.label, required this.count, required this.selected, required this.onTap});

  final String label;
  final int count;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Semantics(
      selected: selected,
      button: true,
      child: Material(
        color: selected ? p.selection : Colors.transparent,
        borderRadius: Sizes.radius,
        child: InkWell(
          onTap: onTap,
          hoverColor: p.hover,
          borderRadius: Sizes.radius,
          child: SizedBox(
            height: Sizes.control,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              child: Row(
                children: [
                  Expanded(child: Text(label, maxLines: 1, overflow: TextOverflow.ellipsis)),
                  const SizedBox(width: 8),
                  Text('$count', style: Type.small.merge(Type.figures).copyWith(color: p.faint)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
