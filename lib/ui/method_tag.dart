import 'package:flutter/material.dart';

import 'palette.dart';

/// The method of a request, in a colour of its own.
class MethodTag extends StatelessWidget {
  const MethodTag(this.method, {super.key});

  final String method;

  static const width = 48.0;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    final (ground, text) = p.methods[method] ?? p.otherMethod;
    return Container(
      width: width,
      height: 18,
      padding: const EdgeInsets.symmetric(horizontal: 4),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: ground, borderRadius: Sizes.tagRadius),
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: Text(method, maxLines: 1, style: Type.tag.copyWith(color: text)),
      ),
    );
  }
}

/// A word about a request at the end of a panel's head, such as its status.
class FactTag extends StatelessWidget {
  const FactTag(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return Container(
      height: 18,
      margin: const EdgeInsets.only(left: 5),
      padding: const EdgeInsets.symmetric(horizontal: 6),
      alignment: Alignment.center,
      decoration: BoxDecoration(color: color == null ? p.sheet : tinted(p, color!), borderRadius: Sizes.tagRadius),
      child: Text(text, maxLines: 1, style: Type.tag.copyWith(color: color ?? p.faint)),
    );
  }
}
