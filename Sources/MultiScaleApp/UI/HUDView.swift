import AppKit
import MultiScaleCore
import SwiftUI

/// The HUD: confirms the app and its scale after a zoom key.
///
/// A 230 × 56 pt pill on the system HUD material with the app icon, the app
/// name, the percentage and five step dots. The one-line variants replace the
/// dots with an 11 pt line and grow to fit it; the takeover variant adds a
/// second row with a "Give it back" button. The HUD presenter hosts it in a
/// panel that ignores the pointer, and the gallery draws every variant.
/// Nothing in it takes focus except the takeover button.
/// Where the "Give it back" button is in the HUD's coordinates.
///
/// The SwiftUI view writes it through a preference; the hosting view reads
/// it for its hit test, so that a click beside the button falls through to
/// the app below while the button itself stays clickable (issue #15).
final class HUDButtonFrame {
  var rect: CGRect = .zero
}

/// The preference that carries the button's frame up out of the layout.
private struct HUDButtonFrameKey: PreferenceKey {
  static let defaultValue = CGRect.zero
  static func reduce(value: inout CGRect, nextValue: () -> CGRect) { value = nextValue() }
}

struct HUDView: View {
  let model: HUDModel
  var actions = HUDActions()
  var options = DisplayOptions.current
  var buttonFrame = HUDButtonFrame()

  var body: some View {
    Group {
      switch model.kind {
      case .steps:
        stepsLayout
      case .fittedMaximum:
        // The large number above already says the percentage.
        lineLayout(Strings.HUD.fittedMaximumLine)
      case .line(let text):
        lineLayout(text)
      case .takeover:
        takeoverLayout
      }
    }
    .background(HUDBackground(options: options))
  }

  /// The usual HUD: icon, name over percentage, and the step dots, at the
  /// fixed 230 × 56 pt.
  private var stepsLayout: some View {
    stepsRow
      .frame(width: Tokens.Size.hud.width, height: Tokens.Size.hud.height)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(announcement)
  }

  /// Icon, name over percentage, and the step dots, without a size of its own.
  private var stepsRow: some View {
    HStack(spacing: Tokens.Space.xs) {
      icon
      nameAndPercent
      Spacer(minLength: Tokens.Space.xs)
      StepDots(percent: model.percent ?? ZoomSteps.base)
    }
    .padding(.horizontal, Tokens.Space.s)
  }

  /// The one-line variants: the line sits under the name and percentage, and
  /// the HUD widens to keep it on one line up to ``Tokens/Size/hudMaxWidth``.
  private func lineLayout(_ text: String) -> some View {
    HStack(alignment: .center, spacing: Tokens.Space.xs) {
      icon
      VStack(alignment: .leading, spacing: 0) {
        nameAndPercent
        Text(text)
          .font(.system(size: Tokens.TypeSize.secondary))
          .foregroundStyle(.primary)
          .fixedSize(horizontal: false, vertical: true)
      }
      Spacer(minLength: 0)
    }
    .padding(.horizontal, Tokens.Space.s)
    .padding(.vertical, Tokens.Space.xs)
    .frame(minWidth: Tokens.Size.hud.width, maxWidth: Tokens.Size.hudMaxWidth, minHeight: Tokens.Size.hud.height)
    .fixedSize()
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(announcement(adding: text))
  }

  /// The first takeover in an app: the usual HUD, then the switch back. It
  /// widens past 230 pt when the second row needs the room.
  private var takeoverLayout: some View {
    VStack(spacing: 0) {
      stepsRow
        .frame(height: Tokens.Size.hud.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(announcement)
      Hairline(options: options)
      HStack(spacing: Tokens.Space.s) {
        Text(Strings.HUD.takeover(model.appName))
          .font(.system(size: Tokens.TypeSize.secondary))
          .foregroundStyle(.secondary)
          .lineLimit(1)
        Spacer(minLength: 0)
        Button(Strings.HUD.giveItBack, action: actions.giveBack)
          .buttonStyle(.link)
          .font(.system(size: Tokens.TypeSize.secondary))
          .accessibilityLabel(Strings.HUD.giveItBackLabel(model.appName))
          .background(
            GeometryReader { geometry in
              Color.clear.preference(key: HUDButtonFrameKey.self, value: geometry.frame(in: .named("hudTakeover")))
            })
      }
      .padding(.horizontal, Tokens.Space.s)
      .padding(.vertical, Tokens.Space.xs)
    }
    .frame(minWidth: Tokens.Size.hud.width, maxWidth: Tokens.Size.hudMaxWidth)
    .fixedSize()
    .coordinateSpace(name: "hudTakeover")
    .onPreferenceChange(HUDButtonFrameKey.self) { buttonFrame.rect = $0 }
  }

  /// The app icon at 32 pt.
  private var icon: some View {
    Image(nsImage: NSImage.appIcon(model.icon))
      .resizable()
      .interpolation(.high)
      .frame(width: Tokens.Size.hudIcon, height: Tokens.Size.hudIcon)
      .accessibilityHidden(true)
  }

  /// The app name over the percentage; the percentage is left out when no
  /// zoom happened.
  private var nameAndPercent: some View {
    VStack(alignment: .leading, spacing: 0) {
      Text(model.appName)
        .font(.system(size: Tokens.TypeSize.body))
        .foregroundStyle(.secondary)
        .lineLimit(1)
        .truncationMode(.middle)
      if let percent = model.percent {
        Text(Strings.HUD.percent(percent))
          .font(.system(size: Tokens.TypeSize.hudPercent, weight: .semibold, design: .rounded).monospacedDigit())
          .foregroundStyle(.primary)
          .lineLimit(1)
      }
    }
  }

  /// What VoiceOver says for the HUD: the app and its percentage.
  private var announcement: String {
    announcement(adding: nil)
  }

  /// What VoiceOver says, with the variant's line when there is one.
  private func announcement(adding line: String?) -> String {
    [model.appName, model.percent.map(Strings.HUD.percent), line].compactMap { $0 }.joined(separator: ", ")
  }
}

/// The five step dots of ``ZoomSteps``, the current one in the accent colour.
///
/// Only ``HUDView`` uses it. A percentage between two steps lights the
/// largest step below it.
struct StepDots: View {
  let percent: Int

  var body: some View {
    let current = ZoomSteps.all.lastIndex { $0 <= percent } ?? 0
    HStack(spacing: Tokens.Size.stepDot) {
      ForEach(Array(ZoomSteps.all.enumerated()), id: \.offset) { index, _ in
        Circle()
          .fill(index == current ? Color.accentColor : Color(nsColor: .tertiaryLabelColor))
          .frame(width: Tokens.Size.stepDot, height: Tokens.Size.stepDot)
          // Size as well as colour: with the Graphite accent the current dot
          // is grey like the others. Scaling keeps the row's layout.
          .scaleEffect(index == current ? Tokens.Size.stepDotCurrentScale : 1)
      }
    }
    .accessibilityHidden(true)
  }
}
