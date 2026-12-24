import 'dart:async';
import 'dart:ui' show FlutterView, PlatformDispatcher;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'palette.dart';

const _channel = MethodChannel('midhop/windows');

/// The windows of the app besides the main one. They share its state, as one
/// Flutter engine draws them all. Where that does not work, [showSheet] opens
/// dialogs within the main window instead.
class Windows extends ChangeNotifier {
  Windows._();
  static final instance = Windows._();

  /// The view of the main window. Zero if there can be no others.
  int _main = 0;

  /// The view of the window that has the keyboard, or had it last.
  final key = ValueNotifier(0);
  final _open = <SheetWindow>[];

  bool get available => _main != 0;

  /// Has to end before the first widget is built.
  Future<void> start() async {
    try {
      _main = key.value = await _channel.invokeMethod<int>('main') ?? 0;
    } on MissingPluginException {
      return; // this system has no windows for it yet
    }
    _channel.setMethodCallHandler((call) async {
      final id = call.arguments as int;
      switch (call.method) {
        case 'key':
          key.value = id;
        case 'close':
          if (_open.where((w) => w._id == id).firstOrNull case final window?) unawaited(_close(window, null));
      }
    });
  }

  /// Opens a window, or brings the one of the same [kind] to the front.
  Future<Object?> _show(SheetWindow window) async {
    if (_open.where((w) => window.kind != null && w.kind == window.kind).firstOrNull case final same?) {
      if (same._id != 0) await _channel.invokeMethod<void>('front', same._id);
      return null;
    }
    _open.add(window);
    try {
      window._id = await _channel.invokeMethod<int>('open') ?? 0;
    } on Object {
      _open.remove(window);
      rethrow;
    }
    notifyListeners();
    return window._result.future;
  }

  Future<void> _close(SheetWindow window, Object? result) async {
    if (!_open.remove(window)) return;
    notifyListeners();
    window._result.complete(result);
    // Nothing may draw into it any more when it goes.
    WidgetsBinding.instance.ensureVisualUpdate();
    await WidgetsBinding.instance.endOfFrame;
    await _channel.invokeMethod<void>('close', window._id);
  }
}

/// Whether what [context] belongs to has the keyboard: it is on the page that is
/// shown, no dialog lies on top, and no other window is in front.
bool hasKeyboard(BuildContext context) {
  final windows = Windows.instance;
  return Visibility.of(context) &&
      (ModalRoute.of(context)?.isCurrent ?? true) &&
      (!windows.available || View.of(context).viewId == windows.key.value);
}

/// Gives [fallback] the focus when nothing else in its window has it, so that
/// keys always arrive somewhere. With [switched], its window has just come to
/// the front, and goes on where it was left.
void keepFocus(FocusNode fallback, {bool switched = false}) {
  final context = fallback.context, now = FocusManager.instance.primaryFocus, there = now?.context;
  if (context == null || !context.mounted || !hasKeyboard(context)) return;
  if (there != null && there.mounted && View.maybeOf(there) != View.of(context)) {
    // A window that opens has the focus before it is in front.
    if (switched) fallback.enclosingScope?.requestFocus();
  } else if (now is FocusScopeNode) {
    fallback.requestFocus();
  }
}

class SheetWindow {
  SheetWindow._(this.kind, this.dismissible, this.builder, this._push);

  final String? kind;
  final bool dismissible;
  final WidgetBuilder builder;
  final Future<Object?> Function(NavigatorState navigator, WidgetBuilder page) _push;
  final _result = Completer<Object?>();
  int _id = 0;
  String? _title;
  Color? _colour;

  /// The window that [context] is the content of, or null in a dialog.
  static SheetWindow? of(BuildContext context) => context.dependOnInheritedWidgetOfExactType<_Scope>()?.window;

  /// Gives the window its title. The first time it also gets its size, and
  /// appears.
  void describe(String title, Color colour, Size size) {
    if (title == _title && colour == _colour) return;
    _title = title;
    _colour = colour;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!Windows.instance._open.contains(this)) return;
      unawaited(
        _channel.invokeMethod<void>('describe', {
          'id': _id,
          'title': title,
          'colour': colour.toARGB32(),
          'width': size.width,
          'height': size.height,
        }),
      );
    });
  }
}

/// Opens a [Sheet] in a window of its own. There is at most one of each
/// [kind]. Escape closes it only if it is [dismissible], so that what was typed
/// is not lost.
Future<T?> showSheet<T>(
  BuildContext context, {
  String? kind,
  bool dismissible = true,
  required WidgetBuilder builder,
}) async {
  final windows = Windows.instance;
  if (!windows.available) {
    return showDialog<T>(context: context, barrierDismissible: dismissible, builder: builder);
  }
  final result = await windows._show(
    SheetWindow._(
      kind,
      dismissible,
      builder,
      (navigator, page) => navigator.push<T>(
        PageRouteBuilder<T>(
          pageBuilder: (context, _, _) => page(context),
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
        ),
      ),
    ),
  );
  return result as T?;
}

/// The main window with [home], and the others. [app] puts around each what
/// it needs to stand alone.
class WindowsView extends StatefulWidget {
  const WindowsView({super.key, required this.home, required this.app});

  final Widget home;
  final Widget Function(Widget home) app;

  @override
  State<WindowsView> createState() => _WindowsViewState();
}

class _WindowsViewState extends State<WindowsView> with WidgetsBindingObserver {
  final _windows = Windows.instance;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _windows.addListener(_changed);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _windows.removeListener(_changed);
    super.dispose();
  }

  void _changed() => setState(() {});

  /// The view of a new window may come after its number.
  @override
  void didChangeMetrics() => _changed();

  @override
  Widget build(BuildContext context) {
    FlutterView? view(int id) => PlatformDispatcher.instance.view(id: id);
    return ViewCollection(
      views: [
        if (view(_windows._main) case final view?)
          View(key: ValueKey(view.viewId), view: view, child: widget.app(widget.home)),
        for (final window in _windows._open)
          if (view(window._id) case final view? when window._id != 0)
            View(key: ValueKey(view.viewId), view: view, child: widget.app(_Host(window))),
      ],
    );
  }
}

/// Lies below the content, which is a route so that it closes like a dialog.
class _Host extends StatefulWidget {
  const _Host(this.window);

  final SheetWindow window;

  @override
  State<_Host> createState() => _HostState();
}

class _HostState extends State<_Host> {
  final _focus = FocusNode(skipTraversal: true);

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_keepFocus);
    Windows.instance.key.addListener(_switched);
    WidgetsBinding.instance.addPostFrameCallback((_) => unawaited(_show()));
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_keepFocus);
    Windows.instance.key.removeListener(_switched);
    _focus.dispose();
    super.dispose();
  }

  /// The keys that close the window need the focus somewhere in it.
  void _keepFocus() => keepFocus(_focus);
  void _switched() => keepFocus(_focus, switched: true);

  Future<void> _show() async {
    if (!mounted) return;
    final window = widget.window;
    final result = await window._push(Navigator.of(context), (context) {
      void close() => unawaited(Navigator.maybePop(context));
      return _Scope(
        window: window,
        child: CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyW, meta: true): close,
            if (window.dismissible) const SingleActivator(LogicalKeyboardKey.escape): close,
          },
          child: Focus(
            focusNode: _focus,
            child: Scaffold(
              backgroundColor: Palette.of(context).sheet,
              body: Builder(builder: window.builder),
            ),
          ),
        ),
      );
    });
    await Windows.instance._close(window, result);
  }

  @override
  Widget build(BuildContext context) => ColoredBox(color: Palette.of(context).sheet);
}

class _Scope extends InheritedWidget {
  const _Scope({required this.window, required super.child});

  final SheetWindow window;

  @override
  bool updateShouldNotify(_Scope old) => window != old.window;
}
