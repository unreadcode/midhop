import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Keeps its child as it is until one of the values in [on] changes. The
/// session reports changes ten times a second, most of which concern only a
/// few rows.
class Memo extends StatefulWidget {
  const Memo({super.key, required this.on, required this.builder});

  final List<Object?> on;
  final Widget Function() builder;

  @override
  State<Memo> createState() => _MemoState();
}

class _MemoState extends State<Memo> {
  late Widget _child = widget.builder();

  @override
  void didUpdateWidget(Memo old) {
    super.didUpdateWidget(old);
    if (!listEquals(old.on, widget.on)) _child = widget.builder();
  }

  @override
  Widget build(BuildContext context) => _child;
}
