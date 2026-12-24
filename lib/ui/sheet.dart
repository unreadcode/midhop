import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';
import 'palette.dart';
import 'windows.dart';

/// Closes the dialog that [context] belongs to, unless it is closing already.
void closeSheet(BuildContext context) {
  if (ModalRoute.of(context)?.isCurrent ?? false) Navigator.pop(context);
}

/// The content of a window: a title, something to see, and buttons at the
/// bottom. Without windows of its own, it is a dialog.
class Sheet extends StatelessWidget {
  const Sheet({
    super.key,
    required this.title,
    required this.width,
    required this.height,
    required this.child,
    this.error = '',
    this.leading,
    this.actions = const [],
  });

  static const _bar = 40.0;

  final String title;
  final double width, height;
  final Widget child;

  /// Shown next to the buttons.
  final String error;
  final Widget? leading;
  final List<Widget> actions;

  Widget _foot(Palette p) => Container(
    decoration: BoxDecoration(
      border: Border(top: BorderSide(color: p.line)),
    ),
    padding: const EdgeInsets.fromLTRB(20, 10, 20, 10),
    child: Row(
      children: [
        ?leading,
        if (leading != null) const SizedBox(width: 12),
        Expanded(
          child: Text(
            error,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: Type.small.copyWith(color: p.danger),
          ),
        ),
        for (final a in actions) Padding(padding: const EdgeInsets.only(left: 8), child: a),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context), t = AppLocalizations.of(context);
    final foot = leading != null || actions.isNotEmpty || error.isNotEmpty;
    if (SheetWindow.of(context) case final window?) {
      window.describe(title, p.band, Size(width, height - _bar));
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Divider(height: 1, thickness: 1, color: p.line),
          Expanded(child: child),
          if (foot) _foot(p),
        ],
      );
    }
    return Dialog(
      insetPadding: const EdgeInsets.all(24),
      clipBehavior: Clip.antiAlias,
      child: SizedBox(
        width: width,
        height: height,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Container(
              height: _bar,
              padding: const EdgeInsets.only(left: 20, right: 8),
              decoration: BoxDecoration(
                color: p.band,
                border: Border(bottom: BorderSide(color: p.line)),
              ),
              child: Row(
                children: [
                  Expanded(child: Text(title, style: Type.title)),
                  IconButton(
                    tooltip: t.close,
                    icon: Icon(CupertinoIcons.xmark, size: 14, color: p.faint),
                    onPressed: () => closeSheet(context),
                  ),
                ],
              ),
            ),
            Expanded(child: child),
            if (foot) _foot(p),
          ],
        ),
      ),
    );
  }
}

/// A text field with its name above it.
class Field extends StatelessWidget {
  const Field({
    super.key,
    this.label = '',
    required this.controller,
    this.hint = '',
    this.mono = false,
    this.fill = false,
    this.autofocus = false,
    this.focusNode,
    this.onChanged,
    this.onSubmitted,
  });

  final String label, hint;
  final TextEditingController controller;
  final bool mono;

  /// Takes all the height there is, for several lines.
  final bool fill;
  final bool autofocus;
  final FocusNode? focusNode;
  final ValueChanged<String>? onChanged, onSubmitted;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final field = TextField(
      controller: controller,
      autofocus: autofocus,
      focusNode: focusNode,
      onChanged: onChanged,
      onSubmitted: onSubmitted,
      expands: fill,
      maxLines: fill ? null : 1,
      textAlignVertical: fill ? TextAlignVertical.top : null,
      style: mono ? Type.mono : Type.body,
      decoration: fieldDecoration(p, hint: hint, mono: mono),
    );
    if (label.isEmpty) return field;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(label, style: Type.small.copyWith(color: p.faint)),
        const SizedBox(height: 4),
        if (fill)
          Expanded(
            child: Semantics(label: label, child: field),
          )
        else
          Semantics(label: label, child: field),
      ],
    );
  }
}

InputDecoration fieldDecoration(Palette p, {String hint = '', bool mono = false}) {
  OutlineInputBorder border(Color color, double width) => OutlineInputBorder(
    borderRadius: Sizes.radius,
    borderSide: BorderSide(color: color, width: width),
  );
  return InputDecoration(
    isDense: true,
    filled: true,
    fillColor: p.field,
    hintText: hint,
    hintStyle: (mono ? Type.mono : Type.body).copyWith(color: p.faint),
    contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
    enabledBorder: border(p.edge, 1),
    focusedBorder: border(p.accent, 1),
  );
}

/// For fields that narrow something down: a magnifier in front, and a button
/// that empties them.
InputDecoration searchDecoration(
  Palette p, {
  required String hint,
  required String clearTip,
  required VoidCallback? onClear,
}) => fieldDecoration(p, hint: hint).copyWith(
  hintMaxLines: 1,
  contentPadding: const EdgeInsets.symmetric(vertical: 7),
  prefixIcon: Icon(CupertinoIcons.search, size: 14, color: p.faint),
  prefixIconConstraints: const BoxConstraints(minWidth: 30),
  suffixIcon: onClear == null
      ? null
      : IconButton(
          tooltip: clearTip,
          icon: Icon(CupertinoIcons.xmark_circle_fill, size: 14, color: p.faint),
          onPressed: onClear,
        ),
  suffixIconConstraints: const BoxConstraints(maxWidth: 28, maxHeight: Sizes.control),
);
