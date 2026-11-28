import AppKit
import MultiScaleCore
import SwiftUI

/// The menu bar item and its popover.
///
/// The glyph has three states: idle, at least one app zoomed, and needs
/// attention. The popover answers "what will Command-plus do here", lists the
/// zoomed apps, and holds the way back: "Restore all windows". Main thread only.
final class StatusItemController: NSObject {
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

  override init() {
    super.init()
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
    hosting.rootView = AnyView(PopoverView(model: makeModel(), actions: actions))
    // The popover takes the keyboard: every control in it works without the mouse.
    NSApp.activate(ignoringOtherApps: true)
    popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
    popover.contentViewController?.view.window?.makeKey()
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
    let size = NSSize(width: 22, height: 18)
    let image = NSImage(size: size, flipped: false) { _ in
      base.draw(in: NSRect(x: 0, y: 3, width: 16, height: 13))
      mark.draw(in: NSRect(x: 12, y: 0, width: 10, height: 9))
      return true
    }
    image.isTemplate = true
    image.accessibilityDescription = description
    return image
  }
}
