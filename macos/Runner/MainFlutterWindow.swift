import Cocoa
import FlutterMacOS

/// The app draws up to the top edge of the window; the traffic lights sit in
/// the bar that it draws there.
class MainFlutterWindow: NSWindow {
  private static let barHeight: CGFloat = 42  // Sizes.toolbar in lib/ui/palette.dart
  private static let lightsLeft: CGFloat = 15
  private var others: SheetWindows?

  override func awakeFromNib() {
    let engine = SheetWindows.makeEngine()
    let flutterViewController =
      engine.map { FlutterViewController(engine: $0, nibName: nil, bundle: nil) } ?? FlutterViewController()
    self.styleMask.insert(.fullSizeContentView)
    self.titlebarAppearsTransparent = true
    self.titleVisibility = .hidden
    self.contentViewController = flutterViewController
    self.setContentSize(NSSize(width: 1280, height: 800))
    self.contentMinSize = NSSize(width: 960, height: 480)
    self.isReleasedWhenClosed = false  // it comes back when the Dock icon is clicked
    self.center()
    self.setFrameAutosaveName("Main")

    RegisterGeneratedPlugins(registry: flutterViewController)
    if engine != nil { others = SheetWindows(main: self, controller: flutterViewController) }
    let channel = FlutterMethodChannel(
      name: "tapira/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      switch call.method {
      case "drag":
        if let event = NSApp.currentEvent { self?.performDrag(with: event) }
        result(nil)
      case "doubleClick":
        self?.titleBarDoubleClicked()
        result(nil)
      case "pickFile":
        let panel = NSOpenPanel()
        panel.canChooseDirectories = call.arguments as? String == "folders"
        self?.ask(panel, result)
      case "pickSave":
        let panel = NSSavePanel()
        panel.nameFieldStringValue = call.arguments as? String ?? ""
        self?.ask(panel, result)
      case "icon":
        let path = call.arguments as? String ?? ""
        DispatchQueue.global(qos: .userInitiated).async {
          let png = Self.icon(of: path)
          DispatchQueue.main.async { result(png.map { FlutterStandardTypedData(bytes: $0) }) }
        }
      case "appearance":
        switch call.arguments as? String {
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        default: NSApp.appearance = nil
        }
        result(nil)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }

  /// The icon of an application. Other programs have none, and the one that the
  /// system shows for them is hard to see on a dark ground.
  private static func icon(of path: String) -> Data? {
    let info = path.hasSuffix(".app") ? Bundle(path: path)?.infoDictionary : nil
    guard info?["CFBundleIconFile"] != nil || info?["CFBundleIconName"] != nil else { return nil }
    let image = NSWorkspace.shared.icon(forFile: path)
    let side = 64  // enough for 32 points on a Retina display
    guard
      let bitmap = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
        hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
      let context = NSGraphicsContext(bitmapImageRep: bitmap)
    else { return nil }
    NSGraphicsContext.saveGraphicsState()
    defer { NSGraphicsContext.restoreGraphicsState() }
    NSGraphicsContext.current = context
    context.imageInterpolation = .high
    image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
    context.flushGraphics()
    return bitmap.representation(using: .png, properties: [:])
  }

  private func ask(_ panel: NSSavePanel, _ result: @escaping FlutterResult) {
    // In front of the window that asks.
    panel.beginSheetModal(for: NSApp.keyWindow ?? self) { answer in
      result(answer == .OK ? panel.url?.path : nil)
    }
  }

  // AppKit puts the buttons back whenever it lays out the title bar.
  override func layoutIfNeeded() {
    super.layoutIfNeeded()
    placeTrafficLights()
  }

  private func placeTrafficLights() {
    guard !styleMask.contains(.fullScreen),
      let close = standardWindowButton(.closeButton),
      let bar = close.superview?.superview
    else { return }
    let frame = NSRect(x: 0, y: self.frame.height - Self.barHeight, width: self.frame.width, height: Self.barHeight)
    if bar.frame != frame { bar.frame = frame }
    for (i, kind) in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton].enumerated() {
      guard let button = standardWindowButton(kind) else { continue }
      let origin = NSPoint(
        x: Self.lightsLeft + CGFloat(i) * 20, y: ((Self.barHeight - button.frame.height) / 2).rounded())
      if button.frame.origin != origin { button.setFrameOrigin(origin) }
    }
  }

  /// Does what the user chose in System Settings.
  private func titleBarDoubleClicked() {
    switch UserDefaults.standard.string(forKey: "AppleActionOnDoubleClick") {
    case "Minimize": performMiniaturize(nil)
    case "None": break
    default: performZoom(nil)
    }
  }
}
