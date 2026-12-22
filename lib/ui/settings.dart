import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/models.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'copy_button.dart';
import 'palette.dart';
import 'segments.dart';
import 'sheet.dart';

Future<void> showSettings(BuildContext context, EngineSession session) async {
  final client = session.client;
  if (client == null) return;
  try {
    final (settings, certificate) = await (client.settings(), client.certificate()).wait;
    if (!context.mounted) return;
    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (_) => SettingsSheet(session: session, settings: settings, certificate: certificate),
    );
  } on ParallelWaitError {
    // The session reports a lost engine.
  }
}

class SettingsSheet extends StatefulWidget {
  const SettingsSheet({super.key, required this.session, required this.settings, required this.certificate});

  final EngineSession session;
  final Settings settings;
  final Certificate certificate;

  @override
  State<SettingsSheet> createState() => _SettingsSheetState();
}

class _SettingsSheetState extends State<SettingsSheet> {
  late String _kind = switch (widget.settings.upstream) {
    'auto' || 'direct' => widget.settings.upstream,
    _ => 'custom',
  };
  late final _address = TextEditingController(text: _kind == 'custom' ? widget.settings.upstream : '');
  late final _hosts = TextEditingController(text: widget.settings.passthrough.join('\n'));
  late Certificate _certificate = widget.certificate;
  bool _busy = false;
  String _error = '';

  @override
  void dispose() {
    _address.dispose();
    _hosts.dispose();
    super.dispose();
  }

  Future<void> _run(Future<void> Function() work) async {
    final gone = AppLocalizations.of(context).stoppedTitle;
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      await work();
    } on EngineError catch (e) {
      if (mounted) setState(() => _error = e.message);
    } on IOException {
      if (mounted) setState(() => _error = gone); // what was typed stays
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _save() => _run(() async {
    await widget.session.connected.saveSettings(
      Settings(
        upstream: _kind == 'custom' ? _address.text.trim() : _kind,
        passthrough: const LineSplitter().convert(_hosts.text),
      ),
    );
    if (mounted) closeSheet(context);
  });

  Future<void> _trust(bool on) => _run(() async {
    on ? await widget.session.connected.trustCertificate() : await widget.session.connected.untrustCertificate();
    final now = await widget.session.connected.certificate();
    if (mounted) setState(() => _certificate = now);
  });

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context), c = _certificate;
    Widget heading(String title, String help) => Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Type.strong),
          if (help.isNotEmpty) Text(help, style: Type.small.copyWith(color: p.faint)),
        ],
      ),
    );
    const gap = SizedBox(height: 24);
    return Sheet(
      title: t.settings,
      width: 620,
      height: 600,
      error: _error,
      actions: [
        TextButton(onPressed: () => closeSheet(context), child: Text(t.cancel)),
        FilledButton(
          onPressed: _busy || _kind == 'custom' && _address.text.trim().isEmpty ? null : () => unawaited(_save()),
          child: Text(t.save),
        ),
      ],
      child: ListView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 20),
        children: [
          heading(t.appearance, ''),
          Align(
            alignment: Alignment.centerLeft,
            child: Segments(
              options: [('dark', t.dark), ('light', t.light), ('system', t.likeSystem)],
              selected: widget.session.prefs.appearance.value,
              // Shows at once, so there is nothing to save.
              onSelect: (v) => setState(() {
                widget.session.prefs
                  ..appearance.value = v
                  ..save();
              }),
            ),
          ),
          gap,
          heading(t.upstream, t.upstreamHelp),
          Align(
            alignment: Alignment.centerLeft,
            child: Segments(
              options: [('auto', t.upstreamAuto), ('direct', t.upstreamDirect), ('custom', t.upstreamCustom)],
              selected: _kind,
              onSelect: (v) => setState(() => _kind = v),
            ),
          ),
          if (_kind == 'custom') ...[
            const SizedBox(height: 8),
            Field(
              controller: _address,
              hint: 'http://127.0.0.1:7890',
              mono: true,
              autofocus: true,
              onChanged: (_) => setState(() {}),
            ),
          ],
          gap,
          heading(t.passthrough, t.passthroughHelp),
          SizedBox(
            height: 110,
            child: Field(controller: _hosts, hint: 'bank.example.com', mono: true, fill: true),
          ),
          gap,
          heading(
            t.certificate,
            '${c.trusted ? t.trusted : t.notTrusted}\n'
            '${t.expires(MaterialLocalizations.of(context).formatShortDate(c.expires.toLocal()))}',
          ),
          Row(
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(t.fingerprint, style: Type.small.copyWith(color: p.faint)),
                    SelectableText(c.fingerprint, style: Type.mono),
                  ],
                ),
              ),
              CopyButton(() => c.fingerprint),
            ],
          ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(child: SelectableText(c.path, style: Type.mono, maxLines: 2, minLines: 1)),
              CopyButton(() => c.path),
            ],
          ),
          const SizedBox(height: 8),
          Align(
            alignment: Alignment.centerLeft,
            child: OutlinedButton(
              onPressed: _busy ? null : () => unawaited(_trust(!c.trusted)),
              child: Text(c.trusted ? t.untrust : t.trust),
            ),
          ),
        ],
      ),
    );
  }
}
