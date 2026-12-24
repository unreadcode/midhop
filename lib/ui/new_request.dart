import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../engine/written.dart';
import '../l10n/app_localizations.dart';
import 'commands.dart';
import 'compose.dart';
import 'drafts.dart';
import 'favorites.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';

enum RequestKind {
  http('HTTP'),
  graphql('GraphQL'),
  socket('WebSocket');

  const RequestKind(this.label);
  final String label;
}

/// With [focus], the first one can be left with the arrow keys at once.
List<Widget> newRequestItems(ValueChanged<RequestKind> onChoose, {bool focus = false}) => [
  for (final kind in RequestKind.values)
    MenuItemButton(
      autofocus: focus && kind == RequestKind.http,
      onPressed: () => onChoose(kind),
      child: Text(kind.label),
    ),
];

/// Lets one choose what a new request is to be.
class NewRequestButton extends StatelessWidget {
  const NewRequestButton({super.key, this.tooltip, this.style, required this.icon, required this.onChoose});

  final String? tooltip;
  final ButtonStyle? style;
  final Widget icon;
  final ValueChanged<RequestKind> onChoose;

  @override
  Widget build(BuildContext context) => MenuAnchor(
    consumeOutsideTap: true,
    alignmentOffset: const Offset(0, 4),
    menuChildren: newRequestItems(onChoose, focus: true),
    builder: (context, menu, _) => IconButton(
      tooltip: tooltip ?? '${AppLocalizations.of(context).compose}  ${Command.compose.keys}',
      style: style,
      icon: icon,
      onPressed: () => menu.isOpen ? menu.close() : menu.open(),
    ),
  );
}

/// Asks about a new request, at first for [group], and opens it.
Future<void> newRequest(
  BuildContext context,
  EngineSession session, {
  RequestKind kind = RequestKind.http,
  String? group,
}) async {
  final draft = await showDialog<RequestDraft>(
    context: context,
    builder: (_) => _New(session: session, kind: kind, group: group ?? session.favorites),
  );
  if (draft != null) Drafts.of(session).open(draft);
}

class _New extends StatefulWidget {
  const _New({required this.session, required this.kind, required this.group});

  final EngineSession session;
  final RequestKind kind;
  final String group;

  @override
  State<_New> createState() => _NewState();
}

class _NewState extends State<_New> {
  final _name = TextEditingController();
  late String _group = widget.group;
  String _method = 'GET';

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _create() => Navigator.pop(
    context,
    RequestDraft(
      group: _group,
      placed: true,
      written: Written(
        name: oneLine(_name.text),
        method: switch (widget.kind) {
          RequestKind.http => _method,
          RequestKind.graphql => 'POST',
          RequestKind.socket => socketMethod,
        },
        url: '',
        kind: widget.kind == RequestKind.graphql ? graphqlBody : '',
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.newKind(widget.kind.label), style: Type.heading),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              if (widget.kind == RequestKind.http) ...[
                Segments(
                  options: [for (final m in requestMethods) (m, m)],
                  selected: _method,
                  onSelect: (m) => setState(() => _method = m),
                ),
                const SizedBox(height: 12),
              ],
              Field(label: t.nameOptional, controller: _name, autofocus: true, onSubmitted: (_) => _create()),
              GroupChoice(session: widget.session, path: _group, onChoose: (path) => setState(() => _group = path)),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
        FilledButton(onPressed: _create, child: Text(t.create)),
      ],
    );
  }
}
