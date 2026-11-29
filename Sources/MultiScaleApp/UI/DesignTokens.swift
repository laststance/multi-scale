import AppKit
import SwiftUI

/// The native design tokens of DESIGN.md, as code.
///
/// The tool must read as part of macOS, so every value here is a system font,
/// a system material or a semantic colour. There is no custom palette. This
/// file is the source of truth; DESIGN.md describes it.
enum Tokens {
  /// Spacing steps, in points.
  enum Space {
    /// Between a label and its caption, and around the stepper's value.
    static let hair: CGFloat = 2
    static let xxs: CGFloat = 4
    static let xs: CGFloat = 8
    static let s: CGFloat = 12
    static let m: CGFloat = 16
    static let l: CGFloat = 20
    static let xl: CGFloat = 24
  }

  /// Corner radii, in points. Windows and the popover use the system's.
  enum Radius {
    static let hud: CGFloat = 14
    static let row: CGFloat = 8
    static let keycap: CGFloat = 6
    /// A control the tool draws itself: the popover's stepper.
    static let control: CGFloat = 6
  }

  /// Type. All sizes are for the system font.
  enum TypeSize {
    static let hudPercent: CGFloat = 28
    static let body: CGFloat = 13
    static let secondary: CGFloat = 11
    static let setupHeading: CGFloat = 22
    static let demoInstruction: CGFloat = 34
  }

  /// Durations, in seconds.
  enum Motion {
    /// The zoom transition: the still scales to its new size.
    static let zoom: TimeInterval = 0.150
    /// The crossfade that replaces the zoom under Reduce Motion.
    static let zoomReduced: TimeInterval = 0.120
    static let hudIn: TimeInterval = 0.120
    static let hudOut: TimeInterval = 0.200
    /// How long the HUD stays after the last key press.
    static let hudHold: TimeInterval = 1.2
    /// How long the first-takeover HUD stays, because it has a button.
    static let hudHoldWithAction: TimeInterval = 4.0
    static let setupToDemo: TimeInterval = 0.250
    /// The nudge of a refused zoom.
    static let refusalNudge: TimeInterval = 0.180
    /// How long the notice after an unclean exit stays.
    static let noticeHold: TimeInterval = 4.0
  }

  /// Sizes of fixed surfaces, in points.
  enum Size {
    static let hud = CGSize(width: 230, height: 56)
    /// The widest a notice gets; a notice with buttons is always this wide.
    static let noticeMaxWidth: CGFloat = 520
    static let popoverWidth: CGFloat = 320
    static let setupWindow = CGSize(width: 520, height: 340)
    static let stepDot: CGFloat = 6
    /// How much larger the current step dot is drawn: 8 points instead of 6.
    static let stepDotCurrentScale: CGFloat = 4.0 / 3.0
    static let hudIcon: CGFloat = 32
    static let stepperHeight: CGFloat = 28
    /// The width of the stepper's minus and plus segments.
    static let stepperSegment: CGFloat = 24
    /// The HUD sits this far below the top edge of the zoomed window.
    static let hudOffsetFromWindowTop: CGFloat = 24
    static let refusalNudge: CGFloat = 4
    /// The widest a one-line HUD grows, so a long line still reads as a HUD.
    static let hudMaxWidth: CGFloat = 440
    /// The icon of a row in the popover and the Settings table.
    static let rowIcon: CGFloat = 20
    /// The icon of the popover's frontmost row.
    static let frontmostIcon: CGFloat = 32
    /// The height of one zoomed-app row in the popover.
    static let popoverRow: CGFloat = 36
    /// The zoomed-apps list scrolls after this many rows.
    static let popoverVisibleRows = 6
    /// The icon of a permission row in the setup window.
    static let permissionIcon: CGFloat = 28
    /// One keycap of the demo instruction.
    static let keycap: CGFloat = 44
    /// The width of the Settings window.
    static let settingsWidth: CGFloat = 520
    /// The height the Settings window opens at, before it remembers its own.
    static let settingsHeight: CGFloat = 560
    /// The columns of the Settings table: Zoom, "⌘ + belongs to" and Remove.
    static let settingsZoomColumn: CGFloat = 44
    static let settingsOwnerColumn: CGFloat = 116
    static let settingsRemoveColumn: CGFloat = 80
    /// The least width of the stepper's percentage, so "100%" and "110%" do not move the buttons.
    static let stepperValue: CGFloat = 40
    /// The symbol inside a permission row's icon.
    static let permissionGlyph: CGFloat = 22
    /// One row of the demo's sample list, and its symbol.
    static let demoRow: CGFloat = 32
    static let demoRowGlyph: CGFloat = 16
    /// The symbol that leads a notice.
    static let noticeIcon: CGFloat = 18
    /// The height of a regular system button, for the one button the tool
    /// draws itself: a notice's primary button.
    static let controlHeight: CGFloat = 22
  }

  /// The menu bar item with its warning badge, in points: the canvas, the
  /// glyph inside it, and the badge in the glyph's lower right corner.
  enum StatusIcon {
    static let canvas = NSSize(width: 22, height: 18)
    static let glyph = NSRect(x: 0, y: 3, width: 16, height: 13)
    static let badge = NSRect(x: 12, y: 0, width: 10, height: 9)
  }
}

/// The accessibility display options the interface reacts to.
///
/// They are read from the system once per draw. The gallery overrides them,
/// so that every appearance can be drawn without changing a system setting.
struct DisplayOptions: Equatable {
  var reduceTransparency: Bool
  var increaseContrast: Bool
  var reduceMotion: Bool

  /// The options the user has set in System Settings.
  static var system: DisplayOptions {
    let workspace = NSWorkspace.shared
    return DisplayOptions(
      reduceTransparency: workspace.accessibilityDisplayShouldReduceTransparency,
      increaseContrast: workspace.accessibilityDisplayShouldIncreaseContrast,
      reduceMotion: workspace.accessibilityDisplayShouldReduceMotion)
  }

  /// An override used by the gallery. `nil` means "ask the system".
  nonisolated(unsafe) static var override: DisplayOptions?

  /// The options in effect.
  static var current: DisplayOptions { override ?? system }

  /// The width of separators and borders: doubled under Increase Contrast,
  /// so every surface draws the system's stronger separator the same way.
  var separatorWidth: CGFloat { increaseContrast ? 2 : 1 }
}

/// A horizontal separator that follows Increase Contrast.
///
/// Used between the sections of the popover, the HUD's takeover row and the
/// setup window's permission rows, instead of `Divider`, whose weight does not
/// change with the display options.
struct Hairline: View {
  var options = DisplayOptions.current

  var body: some View {
    Rectangle()
      .fill(Color(nsColor: .separatorColor))
      .frame(height: options.separatorWidth)
      .accessibilityHidden(true)
  }
}

/// The background of the HUD and of notices: the system HUD material with a
/// hairline, or an opaque window background under Reduce Transparency.
struct HUDBackground: View {
  var options = DisplayOptions.current

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.Radius.hud, style: .continuous)
    ZStack {
      if options.reduceTransparency {
        shape.fill(Color(nsColor: .windowBackgroundColor))
      } else {
        VisualEffect(material: .hudWindow).clipShape(shape)
      }
      shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: options.separatorWidth)
    }
  }
}

/// An AppKit visual effect view for SwiftUI.
struct VisualEffect: NSViewRepresentable {
  let material: NSVisualEffectView.Material

  func makeNSView(context: Context) -> NSVisualEffectView {
    let view = NSVisualEffectView()
    view.material = material
    view.blendingMode = .behindWindow
    view.state = .active
    return view
  }

  func updateNSView(_ view: NSVisualEffectView, context: Context) {
    view.material = material
  }
}
