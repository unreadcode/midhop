import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

import 'palette.dart';

/// A menu to choose one of several values from.
class Choice<T> extends StatelessWidget {
  const Choice({
    super.key,
    this.width,
    this.filled = false,
    required this.tooltip,
    required this.value,
    required this.options,
    required this.onChoose,
  });

  /// As wide as its text if this is null.
  final double? width;

  /// Whether it looks like a button before the pointer is there.
  final bool filled;
  final String tooltip;
  final T value;
  final List<(T, String)> options;
  final ValueChanged<T> onChoose;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return MenuAnchor(
      consumeOutsideTap: true,
      alignmentOffset: const Offset(0, 4),
      menuChildren: [
        for (final (v, name) in options)
          MenuItemButton(
            onPressed: () => onChoose(v),
            trailingIcon: v == value ? Icon(CupertinoIcons.checkmark, size: 12, color: p.accent) : null,
            child: Text(name),
          ),
      ],
      builder: (context, menu, _) => Tooltip(
        message: tooltip,
        child: Semantics(
          button: true,
          child: Material(
            color: filled ? p.raised : Colors.transparent,
            borderRadius: Sizes.radius,
            child: InkWell(
              onTap: () => menu.isOpen ? menu.close() : menu.open(),
              hoverColor: p.hover,
              borderRadius: Sizes.radius,
              mouseCursor: SystemMouseCursors.basic,
              child: SizedBox(
                width: width,
                height: 26,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        fit: width == null ? FlexFit.loose : FlexFit.tight,
                        child: Text(
                          options.where((o) => o.$1 == value).firstOrNull?.$2 ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: filled ? p.ink : p.faint),
                        ),
                      ),
                      const SizedBox(width: 4),
                      Icon(CupertinoIcons.chevron_down, size: 9, color: p.faint),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
