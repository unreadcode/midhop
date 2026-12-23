import 'dart:async';
import 'dart:io';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../engine/client.dart';
import '../engine/session.dart';
import '../l10n/app_localizations.dart';
import 'address_menu.dart';
import 'palette.dart';
import 'phone.dart';
import 'settings.dart';

/// What is going on, at a glance: where the engine listens and whether
/// HTTPS can be read. If capturing did not start, it can be started here.
class StatusStrip extends StatefulWidget {
  const StatusStrip({super.key, required this.session});

  final EngineSession session;

  @override
  State<StatusStrip> createState() => _StatusStripState();
}

class _StatusStripState extends State<StatusStrip> {
  bool _switching = false, _copied = false;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_refused);
    _refused();
  }

  @override
  void dispose() {
    widget.session.removeListener(_refused);
    super.dispose();
  }

  /// Capturing starts with the app. Tells or asks if it could not.
  void _refused() {
    final e = widget.session.takeRefusal();
    if (e == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_explain(e));
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _explain(EngineError e) async {
    final client = widget.session.client;
    if (!e.needsTrust) return _say(e.message);
    if (client != null) await _askForTrust(client);
  }

  Future<void> _capture({bool untrusted = false}) async {
    if (widget.session.client == null) return;
    setState(() => _switching = true);
    try {
      await widget.session.capture(true, untrusted: untrusted);
    } on EngineError catch (e) {
      if (mounted) await _explain(e);
    } on IOException {
      // The session reports a lost engine.
    } finally {
      if (mounted) setState(() => _switching = false);
    }
  }

  /// Asks before the system does. While capture is being turned on, going on
  /// without trust is a choice, too.
  Future<void> _askForTrust(EngineClient client, {bool capturing = true}) async {
    final t = AppLocalizations.of(context);
    final trust = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(t.trustTitle, style: Type.heading),
        content: ConstrainedBox(constraints: const BoxConstraints(maxWidth: 420), child: Text(t.trustBody)),
        actions: [
          TextButton(onPressed: () => Navigator.pop(context), child: Text(t.cancel)),
          if (capturing) TextButton(onPressed: () => Navigator.pop(context, false), child: Text(t.captureAnyway)),
          FilledButton(onPressed: () => Navigator.pop(context, true), child: Text(t.trust)),
        ],
      ),
    );
    if (trust == null || !mounted) return;
    if (!trust) return _capture(untrusted: true);
    try {
      final trusted = await client.trustCertificate();
      unawaited(widget.session.loadCertificate());
      if (trusted && capturing && mounted) await _capture();
    } on EngineError catch (e) {
      if (mounted) _say(e.message);
    } on IOException {
      // The session reports a lost engine.
    }
  }

  Future<void> _share(String ip) async {
    try {
      await widget.session.share(ip);
    } on EngineError catch (e) {
      if (mounted) _say(e.message);
    } on IOException {
      // The session reports a lost engine.
    }
  }

  void _say(String text) => ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(text)));

  Future<void> _copy(String address) async {
    await Clipboard.setData(ClipboardData(text: address));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(seconds: 1));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session, status = s.status, certificate = s.certificate;
    final t = AppLocalizations.of(context), p = Palette.of(context);
    final paused = status?.paused ?? false, local = status?.address ?? '';
    final shared = status?.shared ?? '', address = shared.isEmpty ? local : shared;
    final upstream = status == null || status.upstream == 'direct'
        ? t.directly
        : t.through(status.upstream.replaceFirst('http://', ''));
    return Container(
      height: Sizes.control,
      padding: const EdgeInsets.symmetric(horizontal: 3),
      decoration: BoxDecoration(color: p.sheet, borderRadius: Sizes.radius),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          // Capturing starts by itself, so this is only here if it could not, or
          // if another program ended it.
          if (status != null && status.systemProxy != 'on' && (!s.capturing || status.systemProxy == 'lost'))
            Flexible(
              child: _Part(
                tooltip: t.startCaptureHelp,
                onTap: _switching ? null : () => unawaited(_capture()),
                children: [
                  Icon(CupertinoIcons.play_circle, size: 15, color: p.accent),
                  const SizedBox(width: 5),
                  Flexible(
                    child: _text(t.startCapture, TextStyle(color: p.accent, fontWeight: FontWeight.w500)),
                  ),
                ],
              ),
            ),
          Flexible(
            child: AddressMenu(
              address: local,
              shared: shared,
              onShare: (ip) => unawaited(_share(ip)),
              onCopy: () => unawaited(_copy(address)),
              onPhone: () => unawaited(showPhone(context, s)),
              builder: (open) => _Part(
                tooltip:
                    '${paused ? '${t.pausedNow}\n' : ''}${t.listening(address, upstream)}'
                    '${shared.isEmpty ? '' : '\n${t.sharedNow}'}',
                onTap: open,
                children: [
                  Icon(
                    _copied
                        ? CupertinoIcons.checkmark
                        : paused
                        ? CupertinoIcons.pause_fill
                        : CupertinoIcons.circle_fill,
                    size: _copied || paused ? 11 : 8,
                    color: _copied
                        ? p.success
                        : paused
                        ? p.warning
                        : status?.systemProxy == 'on'
                        ? p.success
                        : p.faint,
                  ),
                  const SizedBox(width: 6),
                  Flexible(child: _text(address, Type.figures)),
                  const SizedBox(width: 5),
                  Icon(CupertinoIcons.chevron_down, size: 9, color: p.faint),
                ],
              ),
            ),
          ),
          if (certificate != null && certificate.trusted)
            _Part(
              tooltip: '${t.certificate}: ${t.trusted}',
              onTap: () => unawaited(showSettings(context, s, at: SettingsPart.certificate)),
              children: [Icon(CupertinoIcons.checkmark_shield, size: 15, color: p.success)],
            )
          else if (certificate != null)
            Flexible(
              child: _Part(
                tooltip: t.untrustedHelp,
                onTap: () {
                  if (s.client case final client?) unawaited(_askForTrust(client, capturing: false));
                },
                children: [
                  Icon(CupertinoIcons.exclamationmark_shield, size: 15, color: p.warning),
                  const SizedBox(width: 5),
                  Flexible(child: _text(t.untrustedShort, TextStyle(color: p.warning))),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _text(String text, TextStyle style) => Text(text, maxLines: 1, overflow: TextOverflow.ellipsis, style: style);
}

/// A piece of the strip that can be clicked.
class _Part extends StatelessWidget {
  const _Part({required this.tooltip, required this.onTap, required this.children});

  final String tooltip;
  final VoidCallback? onTap;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Tooltip(
    message: tooltip,
    child: Semantics(
      button: true,
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          onTap: onTap,
          hoverColor: Palette.of(context).hover,
          borderRadius: Sizes.innerRadius,
          mouseCursor: SystemMouseCursors.basic,
          child: SizedBox(
            height: 22,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 7),
              child: Row(mainAxisSize: MainAxisSize.min, children: children),
            ),
          ),
        ),
      ),
    ),
  );
}
