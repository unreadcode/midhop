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
