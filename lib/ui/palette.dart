import 'package:flutter/cupertino.dart' show CupertinoIcons;
import 'package:flutter/material.dart';

/// All colours of the app. The interface itself is grey, and a colour always
/// means something: that of the theme for what is on, chosen or arriving, green
/// for what is trusted or went well, yellow and red for requests that failed.
/// Methods and JSON have their own.
class Palette extends ThemeExtension<Palette> {
  const Palette({
    required this.chrome,
    required this.band,
    required this.sheet,
    required this.ink,
    required this.faint,
    required this.line,
    required this.raised,
    required this.faintOnSelection,
    required this.onSelection,
    required this.hint,
    required this.field,
    required this.edge,
    required this.hover,
    required this.accent,
    required this.onAccent,
    required this.selection,
    required this.success,
    required this.warning,
    required this.danger,
    required this.codeName,
    required this.codeText,
    required this.codeValue,
    required this.found,
    required this.removed,
    required this.removedWord,
    required this.added,
    required this.addedWord,
    required this.executable,
    required this.onExecutable,
    required this.methods,
    required this.otherMethod,
  });

  // Every text colour reaches a contrast of 4.5 on chrome, band and sheet, and
  // the two for a selection on that.
  const Palette._light({Color accent = const Color(0xFF14713C), Color selection = const Color(0xFFD6D6D6)})
    : this(
        chrome: const Color(0xFFDEDEDE),
        band: const Color(0xFFF5F5F5),
        sheet: const Color(0xFFFFFFFF),
        ink: const Color(0xFF1C1C1C),
        faint: const Color(0xFF5C5C5C),
        hint: const Color(0xFF6E6E6E),
        line: const Color(0xFFDCDCDC),
        edge: const Color(0xFFB0B0B0),
        raised: const Color(0xFFE6E6E6),
        field: const Color(0xFFFFFFFF),
        hover: const Color(0x0D000000),
        accent: accent,
        onAccent: const Color(0xFFFFFFFF),
        selection: selection,
        onSelection: const Color(0xFF111111),
        faintOnSelection: const Color(0xFF474747),
        success: const Color(0xFF14713C),
        warning: const Color(0xFF7E4B00),
        danger: const Color(0xFFB3251B),
        codeName: const Color(0xFF1C1C1C),
        codeText: const Color(0xFF14713C),
        codeValue: const Color(0xFF8F4A00),
        found: const Color(0xFFFFE9A3),
        removed: const Color(0xFFFBEDEB),
        removedWord: const Color(0xFFF6CFCA),
        added: const Color(0xFFEAF5ED),
        addedWord: const Color(0xFFBFE3CA),
        executable: const Color(0xFF5F5F5F),
        onExecutable: const Color(0xFFFFFFFF),
        methods: const {
          'GET': (Color(0xFFDCE9FA), Color(0xFF1B4F91)),
          'POST': (Color(0xFFEAE2FA), Color(0xFF5B3A9E)),
          'PUT': (Color(0xFFD5EEEE), Color(0xFF0F5C5F)),
          'PATCH': (Color(0xFFFBE6D3), Color(0xFF85410B)),
          'DELETE': (Color(0xFFFADFEB), Color(0xFF96255C)),
        },
        otherMethod: const (Color(0xFFE6E6E6), Color(0xFF4A4A4A)),
      );

  // Greys rather than black.
  const Palette._dark({
    Color accent = const Color(0xFF7CE0A3),
    Color onAccent = const Color(0xFF12301F),
    Color selection = const Color(0xFF565656),
  }) : this(
         chrome: const Color(0xFF434343),
         band: const Color(0xFF333333),
         sheet: const Color(0xFF2A2A2A),
         ink: const Color(0xFFF2F2F2),
         faint: const Color(0xFFBEBEBE),
         hint: const Color(0xFF979797),
         line: const Color(0xFF414141),
         edge: const Color(0xFF6A6A6A),
         raised: const Color(0xFF4C4C4C),
         field: const Color(0xFF222222),
         hover: const Color(0x12FFFFFF),
         accent: accent,
         onAccent: onAccent,
         selection: selection,
         onSelection: const Color(0xFFFFFFFF),
         faintOnSelection: const Color(0xFFE2E2E2),
         success: const Color(0xFF7CE0A3),
         warning: const Color(0xFFF2C868),
         danger: const Color(0xFFFF9A92),
         codeName: const Color(0xFFE0E0E0),
         codeText: const Color(0xFF9AD6B0),
         codeValue: const Color(0xFFF0C38E),
         found: const Color(0xFF5C4A12),
         removed: const Color(0xFF4A3230),
         removedWord: const Color(0xFF703A34),
         added: const Color(0xFF2C4434),
         addedWord: const Color(0xFF2F5F43),
         executable: const Color(0xFF5A5A5A),
         onExecutable: const Color(0xFFF2F2F2),
         methods: const {
           'GET': (Color(0xFF294564), Color(0xFFA9D0FF)),
           'POST': (Color(0xFF463A66), Color(0xFFD3C1FF)),
           'PUT': (Color(0xFF21494B), Color(0xFF93DEDF)),
           'PATCH': (Color(0xFF5A402A), Color(0xFFFFC79A)),
           'DELETE': (Color(0xFF5C3148), Color(0xFFFFB3D3)),
         },
         otherMethod: const (Color(0xFF4C4C4C), Color(0xFFE0E0E0)),
       );

  static const light = Palette._light(), dark = Palette._dark();

  /// The light and the dark palette of each theme in Prefs.themes.
  /// None is red, orange or yellow, which tell that something is wrong.
  static const themes = {
    'green': (light, dark),
    'cyan': (
      Palette._light(accent: Color(0xFF0B6070), selection: Color(0xFFC6D9DD)),
      Palette._dark(accent: Color(0xFF74D8E8), onAccent: Color(0xFF0C2E35), selection: Color(0xFF3E5B61)),
    ),
    'blue': (
      Palette._light(accent: Color(0xFF1B57AD), selection: Color(0xFFCAD7EA)),
      Palette._dark(accent: Color(0xFF9CC8FF), onAccent: Color(0xFF10294A), selection: Color(0xFF445873)),
    ),
    'purple': (
      Palette._light(accent: Color(0xFF6339AE), selection: Color(0xFFD9D0EA)),
      Palette._dark(accent: Color(0xFFCDBBFF), onAccent: Color(0xFF2A1C52), selection: Color(0xFF574D75)),
    ),
    'pink': (
      Palette._light(accent: Color(0xFF97286F), selection: Color(0xFFE8CFDF)),
      Palette._dark(accent: Color(0xFFFFABDC), onAccent: Color(0xFF4A1236), selection: Color(0xFF6B4A60)),
    ),
  };

  /// The frame that the panels lie on.
  final Color chrome;

  /// The head of a panel.
  final Color band;

  /// A panel, and the controls that lie on the frame.
  final Color sheet;

  /// Buttons on a panel, and the chosen one of several tabs.
  final Color raised;

  /// Inside of fields.
  final Color field;

  /// Around menus, dialogs and fields.
  final Color edge;

  /// Line numbers, which nobody has to read.
  final Color hint;

  /// Text on the selected row.
  final Color onSelection, faintOnSelection;

  /// Laid over the line under the pointer.
  final Color hover;

  /// Names, strings and other values in JSON.
  final Color codeName, codeText, codeValue;

  /// Behind the places a search found.
  final Color found;

  /// Behind lines that differ in a comparison, and behind the part of them
  /// that does.
  final Color removed, removedWord, added, addedWord;

  /// The icon of a program that has none.
  final Color executable, onExecutable;

  /// Behind and on the tag with the method. None of them is a colour that
  /// tells how a request went.
  final Map<String, (Color, Color)> methods;
  final (Color, Color) otherMethod;

  final Color ink, faint, line, accent, onAccent, selection, success, warning, danger;

  static Palette of(BuildContext context) => Theme.of(context).extension<Palette>()!;

  @override
  Palette copyWith() => this;

  @override
  Palette lerp(Palette? other, double t) => t < .5 || other == null ? this : other;
}

/// How the outcome of a request is shown.
Color signalColor(Palette p, {required int status, required bool failed}) {
  if (failed || status >= 500) return p.danger;
  return status >= 400 ? p.warning : p.success;
}

/// The ground of a tag with a text in [color].
Color tinted(Palette p, Color color) => Color.alphaBlend(color.withValues(alpha: .14), p.sheet);

/// All sizes that more than one place uses, in logical pixels.
abstract final class Sizes {
  /// The bar at the top. MainFlutterWindow.swift places the traffic lights in it.
  static const toolbar = 42.0;

  /// The icons at the left edge.
  static const rail = 46.0;

  /// Between two panels, and around them.
  static const gap = 6.0;

  /// The head of a panel.
  static const head = 36.0;

  /// A request in the list.
  static const row = 28.0;

  /// The line under the panels.
  static const footer = 26.0;

  /// Height of fields, buttons and entries.
  static const control = 28.0;

  /// Height of tabs and buttons in the head of a panel.
  static const tab = 24.0;

  /// Corners of panels, menus and dialogs.
  static const panel = BorderRadius.all(Radius.circular(8));

  /// Corners of fields, buttons and selected rows.
  static const radius = BorderRadius.all(Radius.circular(6));
  static const innerRadius = BorderRadius.all(Radius.circular(5));
  static const tagRadius = BorderRadius.all(Radius.circular(4));
}

/// All text sizes. Colours come from the palette.
abstract final class Type {
  static const caption = TextStyle(fontSize: 11);
  static const small = TextStyle(fontSize: 12);
  static const tag = TextStyle(fontSize: 10, fontWeight: FontWeight.w600, height: 1.2);
  static const body = TextStyle(fontSize: 13, letterSpacing: 0);
  static const title = TextStyle(fontSize: 14, fontWeight: FontWeight.w600);
  static const heading = TextStyle(fontSize: 16, fontWeight: FontWeight.w600);
  static const strong = TextStyle(fontWeight: FontWeight.w600);
  static const figures = TextStyle(fontFeatures: [FontFeature.tabularFigures()]);
  static const mono = TextStyle(
    fontFamily: '.AppleSystemUIFontMonospaced',
    fontFamilyFallback: ['Menlo', 'Consolas', 'monospace'],
    fontSize: 12,
    height: 20 / 12,
  );
}

ThemeData buildTheme(Brightness brightness, [String theme = 'green']) {
  final (light, dark) = Palette.themes[theme]!;
  final p = brightness == Brightness.light ? light : dark;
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
  ButtonStyle button(Color ground, Color text) => ButtonStyle(
    shape: const WidgetStatePropertyAll(shape),
    elevation: const WidgetStatePropertyAll(0),
    minimumSize: const WidgetStatePropertyAll(Size(0, Sizes.control)),
    padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 12)),
    visualDensity: VisualDensity.standard,
    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    textStyle: WidgetStatePropertyAll(base.textTheme.bodyMedium!.merge(Type.body)),
    iconSize: const WidgetStatePropertyAll(14),
    backgroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? ground.withValues(alpha: .5) : ground,
    ),
    foregroundColor: WidgetStateProperty.resolveWith(
      (s) => s.contains(WidgetState.disabled) ? text.withValues(alpha: .5) : text,
    ),
    iconColor: WidgetStatePropertyAll(text),
    overlayColor: WidgetStatePropertyAll(text.withValues(alpha: .1)),
  );
  final plain = button(p.raised, p.ink);
  return base.copyWith(
    scaffoldBackgroundColor: p.chrome,
    splashFactory: NoSplash.splashFactory,
    dividerColor: p.line,
    textTheme: base.textTheme
        .copyWith(bodyMedium: base.textTheme.bodyMedium!.merge(Type.body))
        .apply(bodyColor: p.ink, displayColor: p.ink),
    // The one that finishes a dialog stands out by its brightness.
    filledButtonTheme: FilledButtonThemeData(style: button(p.ink, p.sheet)),
    textButtonTheme: TextButtonThemeData(style: plain),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: plain.copyWith(side: const WidgetStatePropertyAll(BorderSide.none)),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: ButtonStyle(
        shape: const WidgetStatePropertyAll(shape),
        visualDensity: VisualDensity.standard,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        padding: const WidgetStatePropertyAll(EdgeInsets.zero),
        fixedSize: const WidgetStatePropertyAll(Size(Sizes.control, 26)),
        minimumSize: const WidgetStatePropertyAll(Size.zero),
        iconSize: const WidgetStatePropertyAll(15),
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.disabled) ? p.faint.withValues(alpha: .4) : p.faint,
        ),
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? p.accent : Colors.transparent,
      ),
      checkColor: WidgetStatePropertyAll(p.onAccent),
      side: BorderSide(color: p.faint),
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.all(Radius.circular(4))),
      materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.onAccent : p.faint),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.raised),
      trackOutlineColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? p.accent : p.edge),
    ),
    dialogTheme: DialogThemeData(
      elevation: 0,
      backgroundColor: p.sheet,
      shape: RoundedRectangleBorder(
        borderRadius: Sizes.panel,
        side: BorderSide(color: p.edge),
      ),
    ),
    // A line instead of a shadow sets menus off from what is below them.
    menuTheme: MenuThemeData(
      submenuIcon: WidgetStatePropertyAll(Icon(CupertinoIcons.chevron_right, size: 10, color: p.faint)),
      style: MenuStyle(
        backgroundColor: WidgetStatePropertyAll(p.band),
        elevation: const WidgetStatePropertyAll(0),
        padding: const WidgetStatePropertyAll(EdgeInsets.all(5)),
        shape: WidgetStatePropertyAll(
          RoundedRectangleBorder(
            borderRadius: Sizes.panel,
            side: BorderSide(color: p.edge),
          ),
        ),
      ),
    ),
    menuButtonTheme: MenuButtonThemeData(
      style: ButtonStyle(
        visualDensity: VisualDensity.standard,
        minimumSize: const WidgetStatePropertyAll(Size(180, Sizes.control)),
        maximumSize: const WidgetStatePropertyAll(Size(360, Sizes.control)),
        padding: const WidgetStatePropertyAll(EdgeInsets.symmetric(horizontal: 10)),
        shape: const WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: Sizes.innerRadius)),
        textStyle: WidgetStatePropertyAll(base.textTheme.bodyMedium!.merge(Type.body)),
        foregroundColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.disabled) ? p.faint : p.ink),
        overlayColor: WidgetStatePropertyAll(p.ink.withValues(alpha: .12)),
      ),
    ),
    snackBarTheme: const SnackBarThemeData(behavior: SnackBarBehavior.floating, width: 420),
    tooltipTheme: const TooltipThemeData(waitDuration: Duration(milliseconds: 500)),
  );
}
