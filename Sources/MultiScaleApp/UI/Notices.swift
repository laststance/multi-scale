import AppKit
import MultiScaleCore
import SwiftUI

/// What a notice says and offers.
struct NoticeContent: Equatable {
  var text: String
  /// A second, quieter line.
  var detail: String?
  /// The label of the action button, if the notice has one.
  var action: String?
  /// Whether the notice stays until it is dismissed.
  var isSticky: Bool

  /// The notice after windows were restored outside an ordinary reset.
  ///
  /// - Parameters:
  ///   - report: What the restore did.
  ///   - afterCrash: Whether the agent had ended unexpectedly.
  static func restore(_ report: RestoreReport, afterCrash: Bool) -> NoticeContent {
    if let first = report.missing.first {
      return NoticeContent(
        text: Strings.Notices.partialRestore(restored: report.restored, total: report.total, app: first.appName, title: first.title),
        detail: Strings.Notices.lookOnFirstDesktop, action: Strings.Notices.tryAgain, isSticky: true)
    }
    return NoticeContent(
      text: afterCrash ? Strings.Notices.unexpectedQuit : Strings.HUD.partialRestore(restored: report.restored, total: report.total),
      detail: nil, action: nil, isSticky: false)
  }
}

/// A notice: HUD material, one or two lines of text, at most two buttons.
/// A panel that can take the keyboard when it is the only way out.
///
/// Borderless panels never become key, by design everywhere else in the
/// tool: a notice must not steal the focus. In restore-only mode there is
/// nothing else — the agent is not running, the popover does not exist —
/// and the panel's buttons are the only way to close it. There the panel
/// may become key, so that Full Keyboard Access and VoiceOver reach them;
/// it is not made key itself, so the focus is still the user's (issue #29).
final class NoticePanel: NSPanel {
  /// Whether the panel may become key when the user moves the focus to it.
  var acceptsKeyboardFocus = false
  override var canBecomeKey: Bool { acceptsKeyboardFocus }
}

struct NoticeView: View {
  let content: NoticeContent
  var onAction: () -> Void = {}
  var onDismiss: () -> Void = {}

  var body: some View {
    HStack(alignment: .center, spacing: Tokens.Space.s) {
      Image(systemName: content.isSticky ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
        .foregroundStyle(content.isSticky ? Color.orange : Color.green)
        .font(.system(size: Tokens.Size.noticeIcon))
        .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
        Text(content.text)
          .font(.system(size: Tokens.TypeSize.body))
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
        if let detail = content.detail {
          Text(detail)
            .font(.system(size: Tokens.TypeSize.secondary))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
      }
      if content.isSticky {
        Spacer(minLength: Tokens.Space.xs)
        // As in every macOS dialog: the way out first, the action last.
        Button(Strings.Notices.dismiss, action: onDismiss).keyboardShortcut(.cancelAction)
        if let action = content.action {
          Button(action, action: onAction).buttonStyle(NoticePrimaryButtonStyle()).keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(.horizontal, Tokens.Space.m)
    .padding(.vertical, Tokens.Space.s)
    .frame(maxWidth: Tokens.Size.noticeMaxWidth)
    .background(HUDBackground())
    .accessibilityElement(children: .contain)
  }

  /// The notice as it is put into a window, with the width it is measured at.
  ///
  /// Every notice gets its full width to wrap in before anybody measures it.
  /// Measured without one, the height comes out for a width of next to
  /// nothing — a notice that stays was once 2188 points high for two lines
  /// of text, and one that passes, measured right at first, was seen in a
  /// virtual machine to grow to 776 points on a later layout pass while the
  /// virtual displays went away: the window keeps its lower edge, so it grew
  /// past the screen's upper edge and the content in its middle was never
  /// seen. At a width of its own the measurement cannot collapse, on the
  /// first pass or any later one. The presenter and the gallery both take
  /// the view from here, so what the gallery draws is what the screen shows.
  var sized: AnyView {
    AnyView(frame(width: Tokens.Size.noticeMaxWidth))
  }
}

/// The primary button of a notice, filled with the accent colour.
///
/// A notice's panel never becomes key, and a system button shows its accent
/// only in a key window: "Try again" looked exactly like "Dismiss". This
/// style does not depend on the window's state. Only ``NoticeView`` uses it.
struct NoticePrimaryButtonStyle: ButtonStyle {
  var options = DisplayOptions.current

  /// White, as on the system's own filled buttons, where white can be read
  /// on the user's accent colour; dark on Yellow, Orange and Green
  /// (``ContrastRule``).
  private static var labelColor: Color {
    guard let accent = NSColor.controlAccentColor.usingColorSpace(.sRGB) else { return .white }
    let dark = ContrastRule.prefersDarkLabel(
      red: Double(accent.redComponent), green: Double(accent.greenComponent), blue: Double(accent.blueComponent))
    return dark ? .black : .white
  }

  func makeBody(configuration: Configuration) -> some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
    return configuration.label
      .font(.system(size: Tokens.TypeSize.body, weight: .medium))
      .foregroundStyle(Self.labelColor)
      .padding(.horizontal, Tokens.Space.s)
      .frame(height: Tokens.Size.controlHeight)
      .background(shape.fill(Color.accentColor))
      // Increase Contrast: an edge that does not depend on the accent colour.
      .overlay(shape.strokeBorder(Color.primary, lineWidth: options.increaseContrast ? options.separatorWidth : 0))
      .opacity(configuration.isPressed ? 0.75 : 1)
      .contentShape(shape)
  }
}

/// Shows notices at the top centre of the main display.
///
/// A notice is a small panel that never takes focus. No notification
/// permission is asked for. A notice about windows that could not be restored
/// stays until it is dismissed; the others leave after four seconds.
final class NoticePresenter {
  /// Whether notices may take the keyboard when the user moves the focus to
  /// them. Set in restore-only mode, where the notice's buttons are the only
  /// way to close it (issue #29).
  var acceptsKeyboardFocus = false

  static let shared = NoticePresenter()

  private var panel: NSPanel?
  private var dismissal: DispatchWorkItem?
  /// Whether the notice on screen stays until it is dismissed.
  private var showsSticky = false
  /// Whether the notice on screen has a button the user still needs: "Try
  /// again" for windows that are away. It gives way only to a newer notice
  /// of its own kind.
  private var showsAction = false
  /// Ends the notice on screen and tells whoever showed it. Set while a
  /// notice is up.
  private var endActive: ((Bool) -> Void)?
  /// Notices that stay until dismissed and arrived while a notice with a
  /// button was up. They are shown after it, oldest first.
  private var waiting: [(content: NoticeContent, completion: (Bool) -> Void)] = []
  /// Whether a newer notice is taking the place of the one on screen right
  /// now. The notices that wait then stay in their queue.
  private var replacing = false

  /// Shows the notice of a restore.
  ///
  /// - Parameters:
  ///   - report: What the restore did.
  ///   - afterCrash: Whether the agent had ended unexpectedly.
  ///   - completion: Called once when the notice closes. `true` means the
  ///     user chose "Try again".
  func showRestoreNotice(_ report: RestoreReport, afterCrash: Bool, completion: @escaping (Bool) -> Void) {
    show(NoticeContent.restore(report, afterCrash: afterCrash), completion: completion)
  }

  /// Shows a notice.
  ///
  /// - Parameters:
  ///   - content: What it says.
  ///   - completion: Called once when the notice closes, with whether the
  ///     action button was chosen.
  func show(_ content: NoticeContent, completion: @escaping (Bool) -> Void = { _ in }) {
    // A notice about windows that are still away stays until the user has
    // dealt with it: a passing notice must not take its place.
    if showsSticky, panel != nil, !content.isSticky { return }
    // And the one with "Try again" is not pushed aside by another notice
    // that stays either: that button is the user's way to the windows. The
    // newcomer waits for its turn. A newer notice with a button of its own
    // (a newer restore) takes the place: it says what is true now.
    if showsAction, panel != nil, content.action == nil {
      waiting.append((content, completion))
      return
    }
    let started = Date()
    defer {
      // With its size: a notice as high as the screen is one nobody sees.
      let frame = panel?.frame ?? .zero
      Log.info("a notice is on screen after \(Int(Date().timeIntervalSince(started) * 1000)) ms, \(Int(frame.width))x\(Int(frame.height))")
    }
    // The notice that is up ends here, and whoever showed it is told. The
    // notices that wait are not shown now: this one takes the screen, and
    // one of them, shown in between, would stay on screen with nobody to
    // take it down, and its buttons would end this one instead.
    replacing = true
    close()
    replacing = false
    showsSticky = content.isSticky
    showsAction = content.isSticky && content.action != nil
    var finished = false
    let finish: (Bool) -> Void = { [weak self] acted in
      guard !finished else { return }
      finished = true
      // Off the screen first: the completion may show the next notice.
      self?.takeDown()
      completion(acted)
      // The queue moves on when a notice ends by itself or by its buttons,
      // not when a newer one takes its place: that one's end moves it on.
      if self?.replacing == false { self?.showNextWaiting() }
    }
    endActive = finish
    let view = NoticeView(content: content, onAction: { finish(true) }, onDismiss: { finish(false) })
    // Measured once, at the width the view itself has (see ``NoticeView/sized``).
    let hosting = NSHostingView(rootView: view.sized)
    let size = hosting.fittingSize

    let panel = NoticePanel(
      contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered,
      defer: false)
    panel.acceptsKeyboardFocus = acceptsKeyboardFocus
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    // A notice without buttons must never be in the way of a click.
    panel.ignoresMouseEvents = !content.isSticky
    panel.contentView = hosting
    // Never the main screen as such: while a zoomed app is in front, that is
    // one of the tool's own displays, where nobody would see the notice.
    if let screen = DisplayAdapter.realScreens.first ?? NSScreen.screens.first {
      let visible = screen.visibleFrame
      panel.setFrameOrigin(NSPoint(x: visible.midX - size.width / 2, y: visible.maxY - size.height - Tokens.Space.xl))
    }
    panel.alphaValue = 0
    panel.orderFrontRegardless()
    NSAnimationContext.runAnimationGroup { context in
      context.duration = Tokens.Motion.hudIn
      panel.animator().alphaValue = 1
    }
    self.panel = panel
    // VoiceOver says the same words.
    NSAccessibility.post(
      element: NSApp as Any, notification: .announcementRequested,
      userInfo: [
        .announcement: [content.text, content.detail].compactMap { $0 }.joined(separator: " "),
        .priority: NSAccessibilityPriorityLevel.high.rawValue,
      ])

    guard !content.isSticky else { return }
    let work = DispatchWorkItem { finish(false) }
    dismissal = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Tokens.Motion.noticeHold, execute: work)
  }

  /// Takes down the notice with "Try again" once every window is back.
  ///
  /// What it says is no longer true by then, and its button would restore
  /// whatever is zoomed when somebody presses it later. Called by the
  /// interface when a restore that was started elsewhere (the popover, the
  /// key, the command line) came out complete.
  func retireActionNotice() {
    guard showsAction, panel != nil else { return }
    close()
  }

  /// Closes the notice that is showing, if any. Whoever showed it is told
  /// that it closed without its button: a notice never goes without that.
  func close() {
    guard let end = endActive else {
      takeDown()
      return
    }
    end(false)
  }

  /// Takes the panel off the screen and forgets the notice. Tells nobody.
  private func takeDown() {
    dismissal?.cancel()
    dismissal = nil
    panel?.orderOut(nil)
    panel = nil
    showsSticky = false
    showsAction = false
    endActive = nil
  }

  /// Shows the oldest notice that waited for the one with a button to go.
  private func showNextWaiting() {
    guard panel == nil, !waiting.isEmpty else { return }
    let next = waiting.removeFirst()
    show(next.content, completion: next.completion)
  }
}
