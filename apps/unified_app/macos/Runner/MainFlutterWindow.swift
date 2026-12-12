import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)
    IslandHost.shared = IslandHost(messenger: flutterViewController.engine.binaryMessenger)

    super.awakeFromNib()
  }
}

// MARK: - Desktop island

/// A panel that never becomes the key or main window, so a click on the island
/// does not take focus from the meeting app the user is in.
private final class IslandPanel: NSPanel {
  override var canBecomeKey: Bool { false }
  override var canBecomeMain: Bool { false }
}

/// The desktop "island": a small floating panel that is the control surface of
/// the meeting recorder (the meeting that was detected and where it is saved,
/// Record, the recording clock, Stop, the saved file or the error).
///
/// It is its own borderless, transparent, always-on-top panel (on every Space,
/// above full-screen apps), separate from the main window, so it stays on
/// screen when the main window is minimised or in the background. The panel is
/// exactly as big as the island, so everything outside it is the desktop's own.
/// It hosts a second, short-lived Flutter engine that runs the app's own Dart
/// code with --subconscious-island-view and only draws the island. The main
/// engine owns the meeting state: it opens, updates and closes the panel over the
/// "company.ancilla.subconscious/island" channel and gets the user's button
/// presses and the island's position back on the same channel. The view resizes
/// the panel for the state it shows with the "resize" call and asks for native
/// tooltips with the "tooltip" call.
///
/// Positions on the wire are points from the top-left of the primary screen
/// (y grows downwards), like the other runners' pixel positions.
final class IslandHost: NSObject {
  static var shared: IslandHost?

  // Must match IslandMetrics in lib/features/meeting_island/island_view.dart.
  // The panel opens at the compact size (IslandMetrics.compactHeight, one row);
  // the view asks for more height ("resize") for the detected state, which has a
  // folder picker (IslandMetrics.detectedHeight, 76).
  private static let expandedSize = NSSize(width: 380, height: 40)
  private static let collapsedSize = NSSize(width: 48, height: 48)
  private static let topMargin: CGFloat = 12
  /// Opacity while nobody is pointing at the island.
  private static let idleAlpha: CGFloat = 0.5

  private let hostChannel: FlutterMethodChannel
  private var viewChannel: FlutterMethodChannel?
  private var engine: FlutterEngine?
  private var panel: IslandPanel?
  private var payload: [String: Any] = [:]
  private var collapsed = false
  private var dragOffset: NSPoint?

  init(messenger: FlutterBinaryMessenger) {
    hostChannel = FlutterMethodChannel(
      name: "company.ancilla.subconscious/island", binaryMessenger: messenger)
    super.init()
    hostChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handleHost(call, result)
    }
  }

  /// NSWindow.sharingType = .none keeps the window out of screenshots and
  /// recordings made with the window-list APIs. From macOS 15 ScreenCaptureKit
  /// ignores it, so the capability is only reported below that.
  private var hiddenFromCapture: Bool {
    ProcessInfo.processInfo.operatingSystemVersion.majorVersion < 15
  }

  private func handleHost(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "capabilities":
      result(["available": true, "hiddenFromCapture": hiddenFromCapture])
    case "hide":
      close()
      result(nil)
    case "show":
      guard let arguments = arguments else {
        result(FlutterError(code: "invalid_arguments", message: "Expected an argument map.", details: nil))
        return
      }
      if let error = open(arguments) {
        result(FlutterError(code: "island_failed", message: error, details: nil))
      } else {
        result(nil)
      }
    case "update":
      if panel != nil, let arguments = arguments {
        merge(arguments)
        panel?.orderFrontRegardless()
        pushState()
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func merge(_ arguments: [String: Any]) {
    if let state = arguments["state"] { payload["state"] = state }
    if let look = arguments["look"] { payload["look"] = look }
  }

  private func number(_ value: Any?) -> CGFloat? {
    guard let number = value as? NSNumber else { return nil }
    return CGFloat(number.doubleValue)
  }

  /// Moves [frame] (keeping its size) inside the visible area of the screen it
  /// overlaps most, or the nearest one: an island saved on a display that is gone,
  /// or dragged off an edge, comes back into view.
  private func clamped(_ frame: NSRect) -> NSRect {
    let screens = NSScreen.screens
    guard var best = screens.first else { return frame }
    var bestArea: CGFloat = -1
    for screen in screens {
      let overlap = screen.frame.intersection(frame)
      let area = overlap.isNull ? 0 : overlap.width * overlap.height
      if area > bestArea {
        bestArea = area
        best = screen
      }
    }
    if bestArea <= 0 {
      let center = NSPoint(x: frame.midX, y: frame.midY)
      best = screens.min(by: { a, b in
        distance(from: center, to: a.frame) < distance(from: center, to: b.frame)
      }) ?? best
    }
    let area = best.visibleFrame
    var next = frame
    next.origin.x = max(area.minX, min(frame.origin.x, area.maxX - frame.width))
    next.origin.y = max(area.minY, min(frame.origin.y, area.maxY - frame.height))
    return next
  }

  private func distance(from point: NSPoint, to rect: NSRect) -> CGFloat {
    let dx = max(rect.minX - point.x, 0, point.x - rect.maxX)
    let dy = max(rect.minY - point.y, 0, point.y - rect.maxY)
    return dx * dx + dy * dy
  }

  private func open(_ arguments: [String: Any]) -> String? {
    if panel != nil {
      merge(arguments)
      pushState()
      return nil
    }
    let placement = arguments["placement"] as? [String: Any]
    collapsed = (placement?["collapsed"] as? Bool) ?? false
    payload = ["collapsed": collapsed]
    merge(arguments)

    let size = collapsed ? IslandHost.collapsedSize : IslandHost.expandedSize
    var frame = NSRect(origin: .zero, size: size)
    if let x = number(placement?["x"]), let y = number(placement?["y"]),
      let primary = NSScreen.screens.first
    {
      frame.origin = NSPoint(x: x, y: primary.frame.maxY - y - size.height)
    } else if let screen = NSScreen.main ?? NSScreen.screens.first {
      let area = screen.visibleFrame
      frame.origin = NSPoint(
        x: area.midX - size.width / 2,
        y: area.maxY - size.height - IslandHost.topMargin)
    }
    frame = clamped(frame)

    let project = FlutterDartProject()
    project.dartEntrypointArguments = ["--subconscious-island-view"]
    let engine = FlutterEngine(name: "island", project: project, allowHeadlessExecution: true)
    guard engine.run(withEntrypoint: nil) else {
      return "Could not start the island's Flutter engine."
    }
    let controller = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    controller.backgroundColor = .clear

    let channel = FlutterMethodChannel(
      name: "company.ancilla.subconscious/island_view",
      binaryMessenger: engine.binaryMessenger)
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(FlutterMethodNotImplemented)
        return
      }
      self.handleView(call, result)
    }

    let panel = IslandPanel(
      contentRect: frame, styleMask: [.borderless, .nonactivatingPanel],
      backing: .buffered, defer: false)
    panel.contentViewController = controller
    panel.setFrame(frame, display: false)
    panel.isFloatingPanel = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
    panel.hidesOnDeactivate = false
    panel.isReleasedWhenClosed = false
    panel.isOpaque = false
    panel.alphaValue = IslandHost.idleAlpha
    panel.backgroundColor = .clear
    panel.hasShadow = false
    panel.animationBehavior = .none
    panel.sharingType = .none
    // The panel is never the active app's window: tooltips must still show.
    panel.allowsToolTipsWhenApplicationIsInactive = true
    panel.title = "Subconscious island"

    self.engine = engine
    self.viewChannel = channel
    self.panel = panel
    panel.orderFrontRegardless()
    return nil
  }

  private func close() {
    dragOffset = nil
    setTooltip(nil)
    viewChannel?.setMethodCallHandler(nil)
    viewChannel = nil
    if let panel = panel {
      panel.orderOut(nil)
      panel.contentViewController = nil
      panel.close()
    }
    panel = nil
    engine?.shutDownEngine()
    engine = nil
  }

  /// Sets (or, for nil or empty text, clears) the tooltip of the island's view.
  private func setTooltip(_ text: String?) {
    guard let view = panel?.contentViewController?.view else { return }
    if let text = text, !text.isEmpty {
      view.toolTip = text
    } else {
      view.toolTip = nil
    }
  }

  private func pushState() {
    viewChannel?.invokeMethod("state", arguments: payload)
  }

  private func handleView(_ call: FlutterMethodCall, _ result: @escaping FlutterResult) {
    let arguments = call.arguments as? [String: Any]
    switch call.method {
    case "ready":
      result(payload)
    case "control":
      hostChannel.invokeMethod("control", arguments: call.arguments)
      result(nil)
    case "tooltip":
      // A native tooltip: the panel is exactly its content size, so a Flutter
      // tooltip would be clipped. The island view's toolTip is set while the
      // pointer is on a button and cleared when it leaves.
      setTooltip(arguments?["text"] as? String)
      result(true)
    case "active":
      // Half transparent until the pointer is on the island or it is being used.
      panel?.alphaValue = ((arguments?["active"] as? Bool) ?? false) ? 1.0 : IslandHost.idleAlpha
      result(nil)
    case "resize":
      guard let width = number(arguments?["width"]), let height = number(arguments?["height"]),
        width > 0, height > 0
      else {
        result(FlutterError(code: "invalid_arguments", message: "Expected width and height.", details: nil))
        return
      }
      collapsed = (arguments?["collapsed"] as? Bool) ?? collapsed
      payload["collapsed"] = collapsed
      if let panel = panel {
        var frame = panel.frame
        let top = frame.maxY
        frame.size = NSSize(width: width, height: height)
        frame.origin.y = top - height
        panel.setFrame(clamped(frame), display: true)
      }
      notifyPlacement()
      result(nil)
    case "dragStart":
      if let panel = panel {
        let mouse = NSEvent.mouseLocation
        dragOffset = NSPoint(x: mouse.x - panel.frame.origin.x, y: mouse.y - panel.frame.origin.y)
      }
      result(nil)
    case "dragMove":
      if let panel = panel, let offset = dragOffset {
        let mouse = NSEvent.mouseLocation
        panel.setFrameOrigin(NSPoint(x: mouse.x - offset.x, y: mouse.y - offset.y))
      }
      result(nil)
    case "dragEnd":
      if let panel = panel, dragOffset != nil {
        dragOffset = nil
        panel.setFrame(clamped(panel.frame), display: true)
        notifyPlacement()
      }
      result(nil)
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  private func notifyPlacement() {
    guard let panel = panel, let primary = NSScreen.screens.first else { return }
    let frame = panel.frame
    hostChannel.invokeMethod(
      "placement",
      arguments: [
        "x": Double(frame.minX),
        "y": Double(primary.frame.maxY - frame.maxY),
        "collapsed": collapsed,
      ])
  }
}
