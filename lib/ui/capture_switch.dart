import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../engine/client.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'palette.dart';

/// Turns capturing of all apps on and off, and tells where the engine listens.
class CaptureSwitch extends StatefulWidget {
  const CaptureSwitch({super.key, required this.session});

  final EngineSession session;

  @override
  State<CaptureSwitch> createState() => _CaptureSwitchState();
}

class _CaptureSwitchState extends State<CaptureSwitch> {
  bool _switching = false;

  Future<void> _capture(bool on, {bool untrusted = false}) async {
    final client = widget.session.client;
    if (client == null) return;
    setState(() => _switching = true);
    try {
      await client.setSystemProxy(on, untrusted: untrusted);
    } on EngineError catch (e) {
      if (!mounted) return;
      if (e.needsTrust) {
        await _askForTrust(client);
      } else {
        _say(e.message);
      }
    } on IOException {
      // The session reports a lost engine.
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  Future<void> _askForTrust(EngineClient client) async {
    final t = AppLocalizations.of(context);
    final trust = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.trustTitle, style: Type.heading),
        content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: Text(t.trustBody)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
          TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.captureAnyway)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t.trust)),
        ],
      ),
    );
    if (trust == null || !mounted) return;
    if (!trust) return _capture(true, untrusted: true);
    try {
      if (await client.trustCertificate() && mounted) await _capture(true);
    } on EngineError catch (e) {
      if (mounted) _say(e.message);
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  @override
  Widget build(BuildContext context) {
    final status = widget.session.status, t = AppLocalizations.of(context), p = Palette.of(context);
    final upstream = status == null || status.upstream == 'direct'
        ? t.directly
        : t.through(status.upstream.replaceFirst('http://', ''));
    return Tooltip(
      message: t.listening(status?.address ?? '', upstream),
      child: MergeSemantics(
        child: Row(
          children: [
            SizedBox(
              width: 42,
              child: FittedBox(
                child: Switch.adaptive(
                  value: status?.systemProxy == 'on',
                  activeTrackColor: p.accent,
                  onChanged: _switching ? null : (v) => unawaited(_capture(v)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.captureAll,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontWeight: FontWeight.w500),
                  ),
                  Text(
                    status?.address ?? '',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: Type.caption.copyWith(color: p.faint),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
