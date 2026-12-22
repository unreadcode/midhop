import 'package:flutter/material.dart';

/// All colours of the app. Neutral like a system utility: grey around the
/// content, one accent, and colour for the state of a request.
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.chrome,
    required this.sheet,
    required this.ink,
    required this.faint,
    required this.line,
    required this.accent,
    required this.onAccent,
    required this.selection,
    required this.success,
    required this.warning,
    required this.danger,
  });

  // Every text colour reaches a contrast of 4.5 on chrome, sheet and selection.
  static const light = Palette(
    chrome: Color(0xFFF0F0F2),
    sheet: Color(0xFFFFFFFF),
    ink: Color(0xFF1D1D1F),
    faint: Color(0xFF62626A),
    line: Color(0xFFDCDCE0),
    accent: Color(0xFF0A60D0),
    onAccent: Color(0xFFFFFFFF),
    selection: Color(0xFFE3EDFC),
    success: Color(0xFF1B7A3D),
    warning: Color(0xFF8F5600),
    danger: Color(0xFFC4281C),
  );

  static const dark = Palette(
    chrome: Color(0xFF2A2A2D),
    sheet: Color(0xFF1E1E20),
    ink: Color(0xFFF0F0F2),
    faint: Color(0xFFA6A6AE),
    line: Color(0xFF3C3C41),
    accent: Color(0xFF6CB0FF),
    onAccent: Color(0xFF0B1E36),
    selection: Color(0xFF223B59),
    success: Color(0xFF62CC86),
    warning: Color(0xFFF0B252),
    danger: Color(0xFFFF938A),
  );

  /// The surface of the sidebar and the toolbar.
  final Color chrome;

  /// The surface of the list and the detail.
  final Color sheet;
  final Color ink, faint, line, accent, onAccent, selection, success, warning, danger;

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < .5 || other == null ? this : other;
}

/// All sizes that more than one place uses, in logical pixels.
abstract final class Sizes {
  static const sidebar = 196.0;
  static const toolbar = 52.0;
  static const row = 30.0;
  static const header = 28.0;

  /// Height of fields, segments and sidebar entries.
  static const control = 28.0;

  /// Corners of fields, buttons, selected rows and segment groups.
  static const radius = BorderRadius.all(Radius.circular(7));
  static const innerRadius = BorderRadius.all(Radius.circular(5));

  static const gap = 12.0;
}

/// All text sizes. Colours come from the palette.
abstract final class Type {
  static const caption = TextStyle(fontSize: 11);
  static const small = TextStyle(fontSize: 12);
  static const body = TextStyle(fontSize: 13, letterSpacing: 0);
  static const title = TextStyle(fontSize: 15, fontWeight: FontWeight.w600);
  static const heading = TextStyle(fontSize: 18, fontWeight: FontWeight.w600);
  static const strong = TextStyle(fontWeight: FontWeight.w600);
  static const figures = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
  static const mono = TextStyle(
    fontFamily: 'Menlo',
    fontFamilyFallback: ['Consolas', 'monospace'],
    fontSize: 12,
    height: 1.6,
  );
}

ThemeData buildTheme(Brightness brightness) {
  final p = brightness == Brightness.light ? Palette.light : Palette.dark;
  final scheme = ColorScheme.fromSeed(seedColor: p.accent, brightness: brightness).copyWith(
    primary: p.accent,
    onPrimary: p.onAccent,
    surface: p.sheet,
    onSurface: p.ink,
    onSurfaceVariant: p.faint,
    outline: p.line,
    error: p.danger,
  );
  final base = ThemeData(colorScheme: scheme, visualDensity: VisualDensity.compact, extensions: [p]);
  const shape = RoundedRectangleBorder(borderRadius: Sizes.radius);
  final button = ButtonStyle(
    shape: const WidgetStatePropertyAll(shape),
    textStyle: WidgetStatePropertyAll(base.textTheme.bodyMedium!.merge(Type.body)),
  );
  return base.copyWith(
    scaffoldBackgroundColor: p.chrome,
    splashFactory: NoSplash.splashFactory,
    dividerColor: p.line,
    textTheme: base.textTheme
        .copyWith(bodyMedium: base.textTheme.bodyMedium!.merge(Type.body))
        .apply(bodyColor: p.ink, displayColor: p.ink),
    filledButtonTheme: FilledButtonThemeData(style: button),
    textButtonTheme: TextButtonThemeData(style: button),
    iconButtonTheme: const IconButtonThemeData(style: ButtonStyle(shape: WidgetStatePropertyAll(shape))),
    dialogTheme: const DialogThemeData(
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(12))),
    ),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
  );
}
