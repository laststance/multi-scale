import AppKit
import MultiScaleCore
import SwiftUI

/// Shows the HUD over the zoomed window.
///
/// The HUD confirms the app and its scale after a key press, and says in one
/// line why a zoom was refused. It never takes focus and ignores the pointer,
/// except while it offers "Give it back". Main thread only.
/// The HUD's hosting view while it offers "Give it back": only the button
/// takes clicks. Anywhere else the hit test answers nobody, and the click
/// falls through to the app below — the HUD reads as information everywhere
/// except on its one control (issue #15).
final class HUDHostingView<Content: View>: NSHostingView<Content> {
  /// Where the button is, in the view's own coordinates. Written by the view.
  var buttonFrame = HUDButtonFrame()

  override func hitTest(_ point: NSPoint) -> NSView? {
    let hit = super.hitTest(point)
    guard hit != nil else { return nil }
    // A little slack around the small link-styled button, not more: every
    // point of slack is a point the app below does not get.
    let local = convert(point, from: nil)
    guard buttonFrame.rect.insetBy(dx: -4, dy: -4).contains(local) else { return nil }
    return hit
  }
}

final class HUDPresenter {
  private var panel: NSPanel?
  private var dismissal: DispatchWorkItem?

  /// Shows a HUD, or changes the one that is showing in place.
  ///
  /// - Parameters:
  ///   - model: What it says.
  ///   - frame: The zoomed window's frame on screen, in global coordinates.
  ///     Without one the HUD sits at the top centre of the main display.
  ///   - giveBack: Called when the user chooses "Give it back".
  func show(_ model: HUDModel, over frame: CGRect?, giveBack: (() -> Void)? = nil) {
    dismissal?.cancel()
    let offersAction = model.kind == .takeover
    let actions = HUDActions(giveBack: { [weak self] in
      giveBack?()
      self?.hide()
    })
    let hosting = HUDHostingView(rootView: HUDView(model: model, actions: actions))
    let size = hosting.fittingSize

    let panel = self.panel ?? Self.makePanel()
    self.panel = panel
    hosting.rootView.buttonFrame = hosting.buttonFrame
    panel.contentView = hosting
    // Without an action the panel is never in the way of a click. With one,
    // the hit test decides point by point: the button is clickable, and a
    // click anywhere else in the HUD goes to the app below it (issue #15).
    panel.ignoresMouseEvents = !offersAction
    panel.setFrame(WindowServer.appKit(Self.place(size, over: frame)), display: true)
    if !panel.isVisible {
      panel.alphaValue = 0
      panel.orderFrontRegardless()
    }
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Tokens.Motion.hudIn
      panel.animator().alphaValue = 1
    }
    // VoiceOver hears the same words.
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [.announcement: Self.words(of: model), .priority: NSAccessibilityPriorityLevel.high.rawValue])

    let work = DispatchWorkItem { [weak self] in self?.hide() }
    dismissal = work
    DispatchQueue.main.asyncAfter(
      deadline: .now() + (offersAction ? Tokens.Motion.hudHoldWithAction : Tokens.Motion.hudHold), execute: work)
  }

  /// Fades the HUD out.
  func hide() {
    dismissal?.cancel()
    dismissal = nil
    guard let panel, panel.isVisible else { return }
    // On its way out it is nobody's to click: a click where it fades goes
    // to the app behind it. ``show(_:over:giveBack:)`` sets this anew.
    panel.ignoresMouseEvents = true
    NSAnimationContext.runAnimationGroup(
      { context in
        context.duration = Tokens.Motion.hudOut
        panel.animator().alphaValue = 0
      },
      completionHandler: { [weak self] in
        // A HUD shown again meanwhile stays.
        if self?.dismissal == nil { panel.orderOut(nil) }
      })
  }

  private static func makePanel() -> NSPanel {
    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    // Above the picture, on the real display, at its normal size.
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    panel.animationBehavior = .none
    return panel
  }

  /// Where the HUD goes: centred on the window, a little below its top edge,
  /// and always inside the usable area of the screen.
  private static func place(_ size: CGSize, over frame: CGRect?) -> CGRect {
    let primaryHeight = WindowServer.primaryHeight
    // Only real displays: the tool's own displays are screens too, and nobody can see a HUD there.
    let screens = DisplayAdapter.realScreens.map { DisplayAdapter.topLeft($0.visibleFrame, primaryHeight: primaryHeight) }
    // The display that shows most of the window; the main one without a window.
    func shared(_ usable: CGRect) -> CGFloat {
      guard let frame else { return 0 }
      let common = usable.intersection(frame)
      return common.isNull ? 0 : common.width * common.height
    }
    let usable = screens.max { shared($0) < shared($1) } ?? CGRect(origin: .zero, size: size)
    var origin = CGPoint(x: usable.midX - size.width / 2, y: usable.minY + Tokens.Space.xl)
    if let frame, shared(usable) > 0 {
      origin = CGPoint(x: frame.midX - size.width / 2, y: frame.minY + Tokens.Size.hudOffsetFromWindowTop)
    }
    origin.x = min(max(origin.x, usable.minX + Tokens.Space.xs), usable.maxX - size.width - Tokens.Space.xs)
    origin.y = min(max(origin.y, usable.minY + Tokens.Space.xs), usable.maxY - size.height - Tokens.Space.xs)
    return CGRect(origin: origin, size: size)
  }

  /// What VoiceOver hears: the same words the HUD shows.
  private static func words(of model: HUDModel) -> String {
    switch model.kind {
    case .steps: return Strings.HUD.spoken(app: model.appName, percent: model.percent, line: nil)
    case .fittedMaximum: return Strings.HUD.spoken(app: model.appName, percent: model.percent, line: Strings.HUD.fittedMaximumLine)
    case .line(let text): return Strings.HUD.spoken(app: model.appName, percent: model.percent, line: text)
    case .takeover: return Strings.HUD.spoken(app: model.appName, percent: model.percent, line: Strings.HUD.takeoverSpoken(model.appName))
    }
  }
}
