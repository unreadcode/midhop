import 'package:flutter/material.dart';

import 'palette.dart';

/// A few exclusive options side by side.
class Segments<T> extends StatelessWidget {
  const Segments({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelect,
    this.counts = const {},
  });

  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelect;

  /// How much is behind an option, shown in colour after its name.
  final Map<T, int> counts;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    // Long labels go to a second line in a narrow place.
    return Wrap(
      spacing: 2,
      children: [
        for (final (value, label) in options)
          Semantics(
            selected: value == selected,
            button: true,
            child: Material(
              color: value == selected ? p.raised : Colors.transparent,
              borderRadius: Sizes.innerRadius,
              child: InkWell(
                onTap: () => onSelect(value),
                hoverColor: p.hover,
                borderRadius: Sizes.innerRadius,
                mouseCursor: SystemMouseCursors.basic,
                child: SizedBox(
                  height: Sizes.tab,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Center(
                      widthFactor: 1,
                      child: Text.rich(
                        TextSpan(
                          text: label,
                          children: [
                            if (counts[value] case final n?)
                              TextSpan(
                                text: ' $n',
                                style: TextStyle(color: p.accent),
                              ),
                          ],
                        ),
                        maxLines: 1,
                        style: TextStyle(color: value == selected ? p.ink : p.faint),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}
