import Cocoa
import FlutterMacOS

/// The app draws up to the top edge of the window; the traffic lights sit in
/// the bar that it draws there.
class MainFlutterWindow: NSWindow {
  private static let barHeight: CGFloat = 52  // Sizes.toolbar in lib/ui/palette.dart
  private static let lightsLeft: CGFloat = 18

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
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
    let channel = FlutterMethodChannel(
      name: "shunt/window", binaryMessenger: flutterViewController.engine.binaryMessenger)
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
        panel.canChooseDirectories = false
        self?.ask(panel, result)
      case "pickSave":
        let panel = NSSavePanel()
        panel.nameFieldStringValue = call.arguments as? String ?? ""
        self?.ask(panel, result)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }

  private func ask(_ panel: NSSavePanel, _ result: @escaping FlutterResult) {
    panel.beginSheetModal(for: self) { answer in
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
