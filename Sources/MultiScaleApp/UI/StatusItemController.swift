import AppKit
import MultiScaleCore
import SwiftUI

/// The menu bar item and its popover.
///
/// The glyph has three states: idle, at least one app zoomed, and needs
/// attention. The popover answers "what will Command-plus do here", lists the
/// zoomed apps, and holds the way back: "Restore all windows". Main thread only.
final class StatusItemController: NSObject, NSPopoverDelegate {
  /// What the glyph says.
  enum State: Equatable {
    case idle
    case zoomed(Int)
    /// A permission is missing or a restore is pending.
    case attention(String)
  }

  /// Builds the popover's content. Called when the popover opens and on every refresh.
  var makeModel: () -> PopoverModel = { PopoverModel(problem: nil, frontmost: nil, zoomedApps: []) }
  var actions = PopoverActions()

  private let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
  private let popover = NSPopover()
  private let hosting = NSHostingController(rootView: AnyView(EmptyView()))
  private var state = State.idle
  /// An invisible window in the real display's menu bar, for a popover whose
  /// item was pressed on one of the tool's own displays.
  private var anchorWindow: NSWindow?

  override init() {
    super.init()
    popover.delegate = self
    popover.behavior = .transient
    popover.animates = !DisplayOptions.current.reduceMotion
    hosting.sizingOptions = .preferredContentSize
    popover.contentViewController = hosting
    item.button?.target = self
    item.button?.action = #selector(toggle)
    apply(state)
  }

  /// Changes the glyph, its tooltip and its VoiceOver label.
  func update(_ state: State) {
    guard state != self.state else { return }
    self.state = state
    apply(state)
  }

  /// Rebuilds the popover's content while it is open.
  func refresh() {
    guard popover.isShown else { return }
    hosting.rootView = AnyView(PopoverView(model: makeModel(), actions: actions))
  }

  /// Closes the popover.
  func close() {
    popover.performClose(nil)
  }

  @objc private func toggle() {
    if popover.isShown {
      close()
      return
    }
    guard let button = item.button else { return }
    // Read at every opening: the setting can change while the agent runs.
    popover.animates = !DisplayOptions.current.reduceMotion
    hosting.rootView = AnyView(PopoverView(model: makeModel(), actions: actions))
    // The popover takes the keyboard: every control in it works without the mouse.
    NSApp.activate(ignoringOtherApps: true)
    let anchor = realDisplayAnchor(for: button) ?? button
    popover.show(relativeTo: anchor.bounds, of: anchor, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeKey()
  }

  func popoverDidClose(_ notification: Notification) {
    anchorWindow?.orderOut(nil)
  }

  /// A view under the same item in the real display's menu bar, when the item
  /// that was pressed is the one on a display of the tool's own.
  ///
  /// While a zoomed app is in front, the active menu bar is the one of the
  /// display its windows are on. A click lands on the real display's item,
  /// but the keyboard and VoiceOver press the item of the active menu bar:
  /// the popover would open where only the picture shows it, at the zoomed
  /// size. Called by ``toggle()``.
  ///
  /// - Returns: `nil` when the pressed item is on a real display.
  private func realDisplayAnchor(for button: NSStatusBarButton) -> NSView? {
    guard let pressed = button.window else { return nil }
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    // The display the press happened on. `NSScreen` can be missing or stale
    // for the tool's own displays — the item then reports no screen at all —
    // so the geometric fallback reads the same answer from the display list.
    let virtualFrame: CGRect
    if let screen = pressed.screen, let id = DisplayAdapter.displayID(of: screen) {
      guard DisplayAdapter.isVirtual(id) else { return nil }
      virtualFrame = screen.frame
    } else {
      let quartz = DisplayAdapter.topLeft(pressed.frame, primaryHeight: primaryHeight)
      let center = CGPoint(x: quartz.midX, y: quartz.midY)
      guard let ids = DisplayAdapter.onlineDisplayIDs(), let hit = ids.first(where: { CGDisplayBounds($0).contains(center) }),
        DisplayAdapter.isVirtual(hit)
      else { return nil }
      virtualFrame = DisplayAdapter.topLeft(CGDisplayBounds(hit), primaryHeight: primaryHeight)
    }
    guard let real = DisplayAdapter.realScreens.first ?? NSScreen.screens.first else { return nil }
    // An item keeps its distance from the right edge in every menu bar.
    let fromRight = virtualFrame.maxX - pressed.frame.maxX
    let frame = NSRect(
      x: real.frame.maxX - fromRight - pressed.frame.width, y: real.frame.maxY - pressed.frame.height, width: pressed.frame.width,
      height: pressed.frame.height)
    let window = anchorWindow ?? Self.makeAnchorWindow()
    anchorWindow = window
    window.setFrame(frame, display: false)
    window.orderFrontRegardless()
    return window.contentView
  }

  private static func makeAnchorWindow() -> NSWindow {
    let window = NSWindow(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    window.level = .statusBar
    window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    window.contentView = NSView()
    return window
  }

  private func apply(_ state: State) {
    let title: String
    let symbol: String
    var badge = false
    switch state {
    case .idle:
      title = Strings.Popover.statusTitle(zoomedApps: 0)
      symbol = "textformat.size"
    case .zoomed(let count):
      title = Strings.Popover.statusTitle(zoomedApps: count)
      symbol = "textformat.size.larger"
    case .attention(let reason):
      title = Strings.Popover.needsAttention(reason)
      symbol = "textformat.size"
      badge = true
    }
    item.button?.image = Self.glyph(symbol, badge: badge, description: title)
    item.button?.toolTip = title
    item.button?.setAccessibilityLabel(title)
  }

  /// The glyph as a template image: a text-size symbol, not a magnifier,
  /// because Spotlight sits beside it.
  private static func glyph(_ name: String, badge: Bool, description: String) -> NSImage? {
    let base =
      NSImage(systemSymbolName: name, accessibilityDescription: description)
      ?? NSImage(systemSymbolName: "textformat.size", accessibilityDescription: description)
      ?? NSImage(systemSymbolName: "plus.magnifyingglass", accessibilityDescription: description)
    guard let base else { return nil }
    guard badge, let mark = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil) else {
      base.isTemplate = true
      return base
    }
    // The warning badge sits in the lower right corner of the glyph.
    let image = NSImage(size: Tokens.StatusIcon.canvas, flipped: false) { _ in
      base.draw(in: Tokens.StatusIcon.glyph)
      mark.draw(in: Tokens.StatusIcon.badge)
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = description
    return image
  }
}
