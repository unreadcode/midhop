import 'package:flutter/material.dart';

import 'palette.dart';

/// A few exclusive options side by side. [quiet] leaves out the trough, for a
/// choice that belongs to another one above it.
class Segments<T> extends StatelessWidget {
  const Segments({
    super.key,
    required this.options,
    required this.selected,
    required this.onSelect,
    this.quiet = false,
  });

  final List<(T, String)> options;
  final T selected;
  final ValueChanged<T> onSelect;
  final bool quiet;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return DecoratedBox(
      decoration: BoxDecoration(color: quiet ? null : p.line, borderRadius: Sizes.radius),
      child: Padding(
        padding: const EdgeInsets.all(2),
        // Long labels go to a second line in a narrow pane.
        child: Wrap(
          children: [
            for (final (value, label) in options)
              Semantics(
                selected: value == selected,
                button: true,
                child: Material(
                  color: value != selected
                      ? Colors.transparent
                      : quiet
                      ? p.line
                      : p.raised,
                  borderRadius: Sizes.innerRadius,
                  child: InkWell(
                    onTap: () => onSelect(value),
                    borderRadius: Sizes.innerRadius,
                    child: SizedBox(
                      height: Sizes.control - 4,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 10),
                        child: Center(
                          widthFactor: 1,
                          child: Text(
                            label,
                            maxLines: 1,
                            style: Type.small.copyWith(
                              color: value == selected ? p.ink : p.faint,
                              fontWeight: value == selected ? FontWeight.w500 : null,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
