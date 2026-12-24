import 'package:flutter/material.dart';

import '../engine/session.dart';
import '../engine/written.dart';
import '../l10n/app_localizations.dart';
import 'compose.dart';
import 'drafts.dart';
import 'favorites.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';

/// Asks what a new request is to be, at first for [group], and opens it.
Future<void> newRequest(BuildContext context, EngineSession session, {String? group}) async {
  final draft = await showDialog<RequestDraft>(
    context: context,
    builder: (_) => _New(session: session, group: group ?? session.favorites),
  );
  if (draft != null) Drafts.of(session).open(draft);
}

class _New extends StatefulWidget {
  const _New({required this.session, required this.group});

  final EngineSession session;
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
      written: Written(name: oneLine(_name.text), method: _method, url: ''),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context);
    return AlertDialog(
      title: Text(t.compose, style: Type.heading),
      content: SizedBox(
        width: 400,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Segments(
                options: const [('GET', 'HTTP'), (socketMethod, 'WebSocket')],
                selected: _method,
                onSelect: (m) => setState(() => _method = m),
              ),
              const SizedBox(height: 12),
              Field(label: t.favoriteName, controller: _name, autofocus: true, onSubmitted: (_) => _create()),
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
