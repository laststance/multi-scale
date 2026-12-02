import AppKit
import MultiScaleCore
import SwiftUI

/// Shows the HUD over the zoomed window.
///
/// The HUD confirms the app and its scale after a key press, and says in one
/// line why a zoom was refused. It never takes focus and ignores the pointer,
/// except while it offers "Give it back". Main thread only.
final class HUDPresenter {
  private var panel: NSPanel?
  /// The small panel that carries the one clickable thing the HUD ever has.
  ///
  /// macOS delivers a click to the topmost window at its point; a view that
  /// answers nobody in its hit test does not change that — the click is spent.
  /// So pass-through cannot come from the big panel's hit test. It comes from
  /// geometry: the big panel never takes clicks at all, and the only window
  /// of the tool in the way of anything is exactly the button (issue #15).
  private var buttonPanel: NSPanel?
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
    let hosting = NSHostingView(rootView: HUDView(model: model, actions: actions))
    let size = hosting.fittingSize

    let panel = self.panel ?? Self.makePanel()
    self.panel = panel
    panel.contentView = hosting
    // The big panel is never in the way of a click — also while the HUD
    // offers "Give it back". What stays clickable is the small panel that
    // ``placeButtonPanel`` puts exactly over the button, and nothing else.
    panel.ignoresMouseEvents = true
    panel.setFrame(WindowServer.appKit(Self.place(size, over: frame)), display: true)
    if !panel.isVisible {
      panel.alphaValue = 0
      panel.orderFrontRegardless()
    }
    placeButtonPanel(over: panel, model: model, hosting: hosting, offersAction: offersAction, action: actions.giveBack)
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
    buttonPanel?.orderOut(nil)
    guard let panel, panel.isVisible else { return }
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

  /// Puts the button's little panel exactly over the button the HUD drew.
  ///
  /// The HUD's view measures the button's frame through a preference. The
  /// panel carries nothing but an invisible button of the same size, so what
  /// the user sees is the HUD's own drawing, and what the click meets is only
  /// ever the button itself. Everything else in the HUD is holes: a click
  /// there falls to whatever is below, as if the HUD were not there.
  private func placeButtonPanel(
    over panel: NSPanel, model: HUDModel, hosting: NSHostingView<HUDView>, offersAction: Bool, action: @escaping () -> Void
  ) {
    guard offersAction else {
      buttonPanel?.orderOut(nil)
      return
    }
    // The preference is written during layout; laying out now reads it before show time.
    hosting.layoutSubtreeIfNeeded()
    let rect = hosting.rootView.buttonFrame.rect
    guard !rect.isEmpty else {
      buttonPanel?.orderOut(nil)
      return
    }
    let button = NSButton(title: "", target: nil, action: nil)
    button.isBordered = false
    button.wantsLayer = true
    button.layer?.backgroundColor = .clear
    button.setAccessibilityLabel(Strings.HUD.giveItBackLabel(model.appName))
    button.target = ButtonTarget.shared
    button.action = #selector(ButtonTarget.pressed(_:))
    ButtonTarget.shared.action = action
    button.frame = CGRect(origin: .zero, size: rect.size)
    let little = buttonPanel ?? Self.makePanel()
    little.hasShadow = false
    buttonPanel = little
    little.contentView = button
    // The measured frame is in the hosting view's coordinates (top-left
    // inside the panel); the panel's frame is in screen coordinates.
    let panelFrame = panel.frame
    little.setFrame(
      CGRect(
        x: panelFrame.minX + rect.minX - 4, y: panelFrame.minY + panelFrame.height - rect.maxY - 4,
        width: rect.width + 8, height: rect.height + 8),
      display: true)
    little.orderFrontRegardless()
  }

  /// Delivers the invisible button's click. One shared instance: the HUD has
  /// never more than the one button, and the action is written at every show.
  final class ButtonTarget: NSObject {
    static let shared = ButtonTarget()
    var action: (() -> Void)?
    @objc func pressed(_ sender: NSButton) { action?() }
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
