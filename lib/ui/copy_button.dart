import 'dart:async';

import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../l10n/app_localizations.dart';
import 'palette.dart';

/// Copies a text and shows a tick for a moment.
class CopyButton extends StatefulWidget {
  const CopyButton(this.text, {super.key, this.tooltip, this.icon = CupertinoIcons.doc_on_doc, this.size = 15});

  final FutureOr<String> Function() text;
  final String? tooltip;
  final IconData icon;
  final double size;

  @override
  State<CopyButton> createState() => _CopyButtonState();
}

class _CopyButtonState extends State<CopyButton> {
  bool _copied = false;

  Future<void> _copy() async {
    await Clipboard.setData(ClipboardData(text: await widget.text()));
    if (!mounted) return;
    setState(() => _copied = true);
    await Future<void>.delayed(const Duration(seconds: 1));
    if (mounted) setState(() => _copied = false);
  }

  @override
  Widget build(BuildContext context) {
    final t = AppLocalizations.of(context), p = Palette.of(context);
    return IconButton(
      tooltip: _copied ? t.copied : widget.tooltip ?? t.copy,
      icon: Icon(
        _copied ? CupertinoIcons.checkmark : widget.icon,
        size: widget.size,
        color: _copied ? p.success : p.faint,
      ),
      onPressed: () => unawaited(_copy()),
    );
  }
}
