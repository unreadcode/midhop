import Cocoa
import FlutterMacOS

/// The windows besides the main one, see lib/ui/windows.dart. All of them are
/// views of one engine.
class SheetWindows: NSObject, NSWindowDelegate {
  private let engine: FlutterEngine
  private let channel: FlutterMethodChannel
  private weak var main: NSWindow?
  private let mainView: Int64
  private var windows: [Int64: NSWindow] = [:]

  /// An engine that can have several views, or nil if this version of Flutter
  /// does not offer that. It has to be asked for before the first view, and
  /// Flutter has no public name for it yet.
  static func makeEngine() -> FlutterEngine? {
    let several = NSSelectorFromString("enableMultiView")
    let engine = FlutterEngine(name: "main", project: nil, allowHeadlessExecution: true)
    guard engine.responds(to: several) else { return nil }
    engine.perform(several)
    return engine.run(withEntrypoint: nil) ? engine : nil
  }

  init(main: NSWindow, controller: FlutterViewController) {
    self.main = main
    engine = controller.engine
    mainView = controller.viewIdentifier
    channel = FlutterMethodChannel(name: "tapira/windows", binaryMessenger: controller.engine.binaryMessenger)
    super.init()
    channel.setMethodCallHandler { [weak self] call, result in self?.handle(call, result) }
    NotificationCenter.default.addObserver(
      self, selector: #selector(becameKey), name: NSWindow.didBecomeKeyNotification, object: nil)
  }

  private func handle(_ call: FlutterMethodCall, _ result: FlutterResult) {
    let id = (call.arguments as? NSNumber)?.int64Value ?? 0
    switch call.method {
    case "main": result(mainView)
    case "open": result(open())
    case "front":
      if let window = windows[id] {
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
      }
      result(nil)
    case "describe":
      if let about = call.arguments as? [String: Any] { describe(about) }
      result(nil)
    case "close":
      if let window = windows.removeValue(forKey: id) {
        let hadKey = window.isKeyWindow
        window.delegate = nil
        window.close()
        window.contentViewController = nil
        if hadKey, let main, main.isVisible { main.makeKeyAndOrderFront(nil) }
      }
      result(nil)
    default: result(FlutterMethodNotImplemented)
    }
  }

  /// The window appears once it has been described.
  private func open() -> Int64 {
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    let window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
      styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.isRestorable = false
    window.titlebarAppearsTransparent = true  // shows the colour of the window
    window.collectionBehavior = [.fullScreenAuxiliary]
    window.contentViewController = controller
    window.setContentSize(NSSize(width: 640, height: 560))
    window.delegate = self
    windows[controller.viewIdentifier] = window
    return controller.viewIdentifier
  }

  private func describe(_ about: [String: Any]) {
    guard let id = (about["id"] as? NSNumber)?.int64Value, let window = windows[id],
      let title = about["title"] as? String, let colour = (about["colour"] as? NSNumber)?.uint32Value,
      let width = about["width"] as? Double, let height = about["height"] as? Double
    else { return }
    window.title = title
    window.backgroundColor = NSColor(
      srgbRed: CGFloat(colour >> 16 & 255) / 255, green: CGFloat(colour >> 8 & 255) / 255,
      blue: CGFloat(colour & 255) / 255, alpha: 1)
    guard !window.isVisible, !window.isMiniaturized else { return }
    let screen = (main?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
    window.contentMinSize = NSSize(width: min(width, 900), height: min(height, 400))
    let bar = window.frame.height - window.contentLayoutRect.height
    window.setContentSize(NSSize(width: min(width, screen.width), height: min(height, screen.height - bar)))
    // Over the middle of the main window, a little lower for each one there.
    let around = main?.isVisible ?? false ? main!.frame : screen
    var at = NSPoint(x: around.midX - window.frame.width / 2, y: around.midY - window.frame.height / 2)
    while windows.values.contains(where: { $0 !== window && $0.isVisible && $0.frame.origin == at }) {
      at.x += 24
      at.y -= 24
    }
    at.x = max(screen.minX, min(at.x, screen.maxX - window.frame.width)).rounded()
    at.y = max(screen.minY, min(at.y, screen.maxY - window.frame.height)).rounded()
    window.setFrameOrigin(at)
    window.makeKeyAndOrderFront(nil)
  }

  @objc private func becameKey(_ note: Notification) {
    guard let window = note.object as? NSWindow else { return }
    if window === main {
      channel.invokeMethod("key", arguments: mainView)
    } else if let id = windows.first(where: { $0.value === window })?.key {
      channel.invokeMethod("key", arguments: id)
    }
  }

  /// Flutter has to stop drawing first, and then asks for "close".
  func windowShouldClose(_ sender: NSWindow) -> Bool {
    if let id = windows.first(where: { $0.value === sender })?.key { channel.invokeMethod("close", arguments: id) }
    return false
  }
}
