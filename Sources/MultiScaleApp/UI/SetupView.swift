import AppKit
import MultiScaleCore
import SwiftUI

/// The content of the setup window, "Set up multi-scale", 520 × 340 pt.
///
/// First the two permissions with the benefit stated before the ask; when
/// both are granted the content crossfades to the demo, where the user presses
/// ⌘ + on this very window. The setup window controller hosts it, and the
/// gallery draws every row state and every demo moment.
struct SetupView: View {
  let model: SetupModel
  var actions = SetupActions()
  var options = DisplayOptions.current

  var body: some View {
    ZStack {
      switch model.phase {
      case .permissions:
        PermissionsContent(model: model, actions: actions, options: options)
          .transition(.opacity)
      case .demo(let state):
        DemoContent(state: state, actions: actions, options: options)
          .transition(.opacity)
      case .tapOff:
        TapOffContent(actions: actions)
          .transition(.opacity)
      }
    }
    // A crossfade moves nothing, so it also runs with Reduce Motion. The view
    // alone owns it; the controller only changes the phase.
    .animation(.easeInOut(duration: Tokens.Motion.setupToDemo), value: model.phase)
    .frame(width: Tokens.Size.setupWindow.width, height: Tokens.Size.setupWindow.height)
  }
}

/// The permissions phase: heading, the two rows, the capture note and the
/// footer. Only ``SetupView`` uses it.
struct PermissionsContent: View {
  let model: SetupModel
  let actions: SetupActions
  let options: DisplayOptions

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Space.s) {
      VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
        Text(Strings.Setup.heading)
          .font(.system(size: Tokens.TypeSize.setupHeading, weight: .bold))
          .accessibilityAddTraits(.isHeader)
        Text(Strings.Setup.subheading)
          .font(.system(size: Tokens.TypeSize.body))
          .foregroundStyle(.secondary)
      }
      VStack(spacing: 0) {
        // One row at a time carries the screen's next step: Accessibility
        // first, then Screen Recording.
        PermissionRow(permission: .accessibility, state: model.accessibility, isNext: !model.accessibility.isGranted, actions: actions)
        Hairline(options: options)
        PermissionRow(
          permission: .screenRecording, state: model.screenRecording,
          isNext: model.accessibility.isGranted && model.screenRecording != .granted, actions: actions)
      }
      .background(
        RoundedRectangle(cornerRadius: Tokens.Radius.row, style: .continuous).fill(Color(nsColor: .quaternarySystemFill))
      )
      .overlay(
        RoundedRectangle(cornerRadius: Tokens.Radius.row, style: .continuous)
          .strokeBorder(Color(nsColor: .separatorColor), lineWidth: options.separatorWidth)
      )
      Text(Strings.Setup.indicatorNote)
        .font(.system(size: Tokens.TypeSize.secondary))
        .foregroundStyle(.secondary)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      HStack {
        Spacer()
        // Both are switched on, but Screen Recording takes effect only after a restart.
        Text(
          model.accessibility.isGranted && model.screenRecording == .restartNeeded
            ? Strings.Setup.footerRestart : Strings.Setup.footer(granted: model.grantedCount)
        )
        .monospacedDigit()
        .font(.system(size: Tokens.TypeSize.body))
        .foregroundStyle(.secondary)
      }
    }
    .padding(.horizontal, Tokens.Space.xl)
    .padding(.vertical, Tokens.Space.m)
  }
}

/// One permission: its symbol, name and reason, and on the right what the
/// user can do now. "Still waiting" adds the reset path under it.
///
/// Drawn twice by ``PermissionsContent``. VoiceOver reads the name with
/// "Granted" or "Not granted" as the value.
struct PermissionRow: View {
  let permission: Permission
  let state: PermissionState
  /// Whether this row's button is the one next step of the window. It is
  /// then the prominent button, and Return presses it.
  var isNext = false
  let actions: SetupActions

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Space.xs) {
      HStack(alignment: .center, spacing: Tokens.Space.s) {
        Image(systemName: permission == .accessibility ? "accessibility" : "record.circle")
          .font(.system(size: Tokens.Size.permissionGlyph))
          .foregroundStyle(Color.accentColor)
          .frame(width: Tokens.Size.permissionIcon, height: Tokens.Size.permissionIcon)
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: Tokens.Space.hair) {
          Text(permission.name)
            .font(.system(size: Tokens.TypeSize.body, weight: .semibold))
          // After 20 seconds the question about the reset takes the reason's
          // place: the user has read the reason, and two such rows must fit.
          Text(isStillWaiting ? Strings.Setup.alreadyEnabled : permission.reason)
            .font(.system(size: Tokens.TypeSize.secondary))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(permission.name)
        .accessibilityValue(state.isGranted ? Strings.Setup.granted : Strings.Setup.notGranted)
        // The same words as on screen: after 20 seconds that is the question about the reset.
        .accessibilityHint(isStillWaiting ? Strings.Setup.alreadyEnabled : permission.reason)
        Spacer(minLength: Tokens.Space.xs)
        trailing
      }
      if case .stillWaiting(let command) = state {
        resetPath(command)
      }
    }
    .padding(.horizontal, Tokens.Space.s)
    .padding(.vertical, Tokens.Space.xs)
  }

  /// What the right side of the row shows for each state.
  @ViewBuilder private var trailing: some View {
    switch state {
    case .notGranted:
      nextStep(
        Button(Strings.Setup.openSystemSettings) { actions.openSystemSettings(permission) }
          .accessibilityLabel(Strings.Setup.openSystemSettingsLabel(permission.name)))
    case .stillWaiting:
      // The reset path under the row says why. The button stays: a user who
      // never turned the switch on needs a way back to the pane. It is small,
      // so the reason keeps its width and both rows still fit the fixed window.
      HStack(spacing: Tokens.Space.xs) {
        ProgressView().controlSize(.small)
          .accessibilityLabel(Strings.Setup.waiting)
        Button(Strings.Setup.openSystemSettings) { actions.openSystemSettings(permission) }
          .controlSize(.small)
          .accessibilityLabel(Strings.Setup.openSystemSettingsLabel(permission.name))
      }
    case .waiting:
      HStack(spacing: Tokens.Space.xs) {
        ProgressView().controlSize(.small)
        Text(Strings.Setup.waiting)
          .font(.system(size: Tokens.TypeSize.body))
          .foregroundStyle(.secondary)
      }
      .accessibilityElement(children: .combine)
    case .granted:
      // Only the check is green: system green as text is too weak on a light window.
      Label {
        Text(Strings.Setup.granted).foregroundStyle(.secondary)
      } icon: {
        Image(systemName: "checkmark.circle.fill").foregroundStyle(Color.green)
      }
      .font(.system(size: Tokens.TypeSize.body))
    case .restartNeeded:
      nextStep(Button(Strings.Setup.restart, action: actions.restart))
    }
  }

  /// Makes a button the window's one prominent, default button when this row
  /// carries the next step; otherwise it stays an ordinary button.
  @ViewBuilder private func nextStep(_ button: some View) -> some View {
    if isNext {
      button.buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
    } else {
      button
    }
  }

  private var isStillWaiting: Bool {
    if case .stillWaiting = state { return true }
    return false
  }

  /// MS1003: the permission is on but macOS does not see it for this build.
  /// The command that resets the grant, with a button that copies it.
  private func resetPath(_ command: String) -> some View {
    HStack(spacing: Tokens.Space.xs) {
      Text(command)
        .font(.system(size: Tokens.TypeSize.secondary, design: .monospaced))
        .lineLimit(1)
        .truncationMode(.middle)
        .textSelection(.enabled)
        .help(command)
      Spacer(minLength: Tokens.Space.xs)
      Button(Strings.Setup.copy) { actions.copyCommand(command) }
        .controlSize(.small)
        .accessibilityLabel(Strings.Setup.copyLabel(permission.name))
    }
  }
}

/// The tap-off line: both permissions are granted, yet keys and clicks do
/// not reach the tool (MS1003). "Press ⌘ +" must never say otherwise, so the
/// demo waits for the tap; this offers the restart the popover offers.
///
/// Only ``SetupView`` uses it.
struct TapOffContent: View {
  let actions: SetupActions

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Space.s) {
      Text(Strings.Setup.tapOffHeading)
        .font(.headline)
      Text(Strings.HUD.keysNotFollowed)
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: 0)
      HStack {
        Spacer()
        Button(Strings.Setup.restart, action: actions.restart)
          .keyboardShortcut(.defaultAction)
      }
    }
    .padding(.horizontal, Tokens.Space.xl)
    .padding(.vertical, Tokens.Space.l)
  }
}

/// The demo: "Press ⌘ +" on this window, then "That's it.", or the failure.
///
/// Only ``SetupView`` uses it. The list of three rows stays in place through
/// every moment so nothing jumps when the window zooms.
struct DemoContent: View {
  let state: DemoState
  let actions: SetupActions
  let options: DisplayOptions

  var body: some View {
    VStack(alignment: .leading, spacing: Tokens.Space.s) {
      instruction
      message
      sampleList
      Spacer(minLength: 0)
      // After the zoom, and after a failed one, "Done" is the way out.
      if state != .before {
        HStack {
          Spacer()
          Button(Strings.Setup.done, action: actions.done)
            .keyboardShortcut(.defaultAction)
        }
      }
    }
    .padding(.horizontal, Tokens.Space.xl)
    .padding(.vertical, Tokens.Space.l)
  }

  /// The heading once the key was pressed: what happened, in three words.
  private static func heading(for state: DemoState) -> String {
    switch state {
    case .before, .after: return Strings.Setup.demoDone
    case .failed: return Strings.Setup.demoFailedHeading
    case .notPutBack: return Strings.Setup.demoNotPutBackHeading
    }
  }

  /// "Press ⌘ +" with keycaps, or "That's it." after the first zoom.
  @ViewBuilder private var instruction: some View {
    if state != .before {
      // A failed zoom must not keep telling the user to press the key again.
      Text(Self.heading(for: state))
        .font(.system(size: Tokens.TypeSize.demoInstruction, weight: .bold))
        .frame(height: Tokens.Size.keycap)
        .accessibilityAddTraits(.isHeader)
    } else {
      HStack(spacing: Tokens.Space.xs) {
        Text(Strings.Setup.demoPress)
          .font(.system(size: Tokens.TypeSize.demoInstruction, weight: .bold))
        ForEach(Strings.Setup.demoKeycaps, id: \.self) { key in
          Keycap(key: key, options: options)
        }
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(Strings.Setup.demoInstruction)
      .accessibilityAddTraits(.isHeader)
    }
  }

  /// The body text, the two rule lines, or the failure line.
  @ViewBuilder private var message: some View {
    switch state {
    case .before:
      Text(Strings.Setup.demoBody)
        .font(.system(size: Tokens.TypeSize.body))
        .fixedSize(horizontal: false, vertical: true)
    case .after:
      VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
        Text(Strings.Setup.demoRule)
        Text(Strings.Setup.demoSoftness).foregroundStyle(.secondary)
      }
      .font(.system(size: Tokens.TypeSize.body))
      .fixedSize(horizontal: false, vertical: true)
    case .notPutBack:
      // The zoom worked; what failed is the way back. Naming a failed zoom
      // here would send the user looking for the wrong problem.
      HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(Color.orange)
          .accessibilityHidden(true)
        Text(Strings.Setup.demoNotPutBack)
          .font(.system(size: Tokens.TypeSize.body))
          .fixedSize(horizontal: false, vertical: true)
      }
    case .failed(let code):
      HStack(alignment: .firstTextBaseline, spacing: Tokens.Space.xs) {
        Image(systemName: "exclamationmark.triangle.fill")
          .foregroundStyle(Color.orange)
          .accessibilityHidden(true)
        Text(Self.markdown(Strings.Setup.demoFailed(code: code)))
          .font(.system(size: Tokens.TypeSize.body))
          .fixedSize(horizontal: false, vertical: true)
        Spacer(minLength: Tokens.Space.xs)
        Button(Strings.Setup.copy) { actions.copyCommand(Strings.Setup.doctorCommand) }
          .controlSize(.small)
          .accessibilityLabel(Strings.Setup.copyDoctorLabel)
      }
    }
  }

  /// The sample list: Installed, Upgrades, Services.
  private var sampleList: some View {
    let symbols = ["arrow.down.circle", "arrow.up.circle", "gearshape"]
    return VStack(spacing: 0) {
      ForEach(Array(Strings.Setup.demoRows.enumerated()), id: \.offset) { index, title in
        // Separate the rows, not the list from its border.
        if index > 0 { Hairline(options: options) }
        HStack(spacing: Tokens.Space.s) {
          Image(systemName: symbols[index % symbols.count])
            .font(.system(size: Tokens.Size.demoRowGlyph))
            .foregroundStyle(.secondary)
            .frame(width: Tokens.Size.rowIcon)
            .accessibilityHidden(true)
          Text(title).font(.system(size: Tokens.TypeSize.body))
          Spacer()
        }
        .padding(.horizontal, Tokens.Space.s)
        .frame(height: Tokens.Size.demoRow)
      }
    }
    .background(RoundedRectangle(cornerRadius: Tokens.Radius.row, style: .continuous).fill(Color(nsColor: .quaternarySystemFill)))
    .overlay(
      RoundedRectangle(cornerRadius: Tokens.Radius.row, style: .continuous)
        .strokeBorder(Color(nsColor: .separatorColor), lineWidth: options.separatorWidth))
  }

  /// Renders the inline code span of a string such as "Run `multi-scale
  /// doctor`." in the monospaced font; plain text if it does not parse.
  static func markdown(_ text: String) -> AttributedString {
    (try? AttributedString(markdown: text)) ?? AttributedString(text)
  }
}

/// One keycap of the demo instruction: the key's symbol in a rounded square.
///
/// Only ``DemoContent`` uses it.
struct Keycap: View {
  let key: String
  let options: DisplayOptions

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.Radius.keycap, style: .continuous)
    Text(key)
      .font(.system(size: Tokens.TypeSize.setupHeading, weight: .semibold))
      .frame(width: Tokens.Size.keycap, height: Tokens.Size.keycap)
      .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
      .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: options.separatorWidth))
  }
}
