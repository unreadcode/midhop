import 'package:flutter/material.dart';

import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'capture_switch.dart';
import 'palette.dart';
import 'window.dart';

/// Narrows the list to one host. Source programs get a section above the hosts
/// once the engine reports them.
class Sidebar extends StatelessWidget {
  const Sidebar({super.key, required this.session});

  final EngineSession session;

  @override
  Widget build(BuildContext context) {
    final s = session, t = AppLocalizations.of(context), p = Palette.of(context);
    final chosen = s.filter.host;
    final hosts = [
      // Stays visible after the list was cleared, so that it can be undone.
      if (chosen.isNotEmpty && !s.hosts.any((h) => h.host == chosen)) HostCount(chosen, 0),
      ...s.hosts,
    ];
    void choose(String host) => s.setFilter(s.filter.copyWith(host: host));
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
            child: _Entry(label: t.allRequests, count: s.hostTotal, selected: chosen.isEmpty, onTap: () => choose('')),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 5),
            child: Text(t.hosts, style: Type.caption.merge(Type.strong).copyWith(color: p.faint)),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.symmetric(horizontal: 10),
              itemExtent: Sizes.control,
              itemCount: hosts.length,
              itemBuilder: (context, i) => _Entry(
                label: hosts[i].host,
                count: hosts[i].count,
                selected: hosts[i].host == chosen,
                onTap: () => choose(hosts[i].host),
              ),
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
