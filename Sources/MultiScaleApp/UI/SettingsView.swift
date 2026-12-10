import AppKit
import MultiScaleCore
import SwiftUI

/// The content of the Settings window: one grouped form.
///
/// General, Shortcuts (read-only in the first version), the apps with a
/// remembered zoom or a key override, and About. Controls show the model's
/// values and report changes through ``SettingsActions``; the runtime saves
/// the change and hands in a new model. The Settings window controller hosts
/// it, and the gallery draws it with and without apps.
struct SettingsView: View {
  let model: SettingsModel
  var actions = SettingsActions()

  var body: some View {
    Form {
      generalSection
      shortcutsSection
      appsSection
      aboutSection
    }
    .formStyle(.grouped)
    .frame(width: Tokens.Size.settingsWidth)
  }

  // MARK: Sections

  /// The four switches and "Show the demo".
  private var generalSection: some View {
    Section(Strings.SettingsText.general) {
      Toggle(isOn: binding(model.launchAtLogin, actions.setLaunchAtLogin)) {
        Text(Strings.SettingsText.launchAtLogin)
        // A switch that cannot work says why instead of failing silently.
        if !model.launchAtLoginAvailable {
          Text(Strings.SettingsText.launchAtLoginUnavailable)
        }
        if let error = model.launchAtLoginError {
          Text(error)
        } else if model.launchAtLoginNeedsApproval {
          // macOS asked the user to allow it; the switch alone would read "off".
          Text(Strings.SettingsText.launchAtLoginNeedsApproval)
        }
      }
      .disabled(!model.launchAtLoginAvailable)
      Toggle(Strings.SettingsText.showHUD, isOn: binding(model.showHUD, actions.setShowHUD))
      Toggle(Strings.SettingsText.showHint, isOn: binding(model.showHint, actions.setShowHint))
      Toggle(isOn: binding(model.keepPointerSpeed, actions.setKeepPointerSpeed)) {
        Text(Strings.SettingsText.keepPointerSpeed)
        // A switch that does nothing in this version says so.
        if !model.keepPointerSpeedAvailable {
          Text(Strings.SettingsText.keepPointerSpeedUnavailable)
        }
      }
      .disabled(!model.keepPointerSpeedAvailable)
      HStack {
        Spacer()
        Button(Strings.SettingsText.showDemo, action: actions.showDemo)
      }
    }
  }

  /// The shortcuts and the two rules that say when they are taken.
  private var shortcutsSection: some View {
    Section {
      shortcut(Strings.SettingsText.zoomIn, Strings.SettingsText.either(Strings.Keys.zoomIn, Strings.Keys.alwaysZoomIn))
      shortcut(Strings.SettingsText.zoomOut, Strings.SettingsText.either(Strings.Keys.zoomOut, Strings.Keys.alwaysZoomOut))
      shortcut(Strings.SettingsText.reset, Strings.SettingsText.either(Strings.Keys.reset, Strings.Keys.alwaysReset))
      shortcut(Strings.SettingsText.restoreAll, Strings.Keys.restoreAll)
    } header: {
      Text(Strings.SettingsText.shortcuts)
    } footer: {
      VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
        Text(Strings.SettingsText.ownershipRule)
        Text(Strings.SettingsText.resetRule)
        Text(Strings.SettingsText.restoreRule)
      }
      .font(.system(size: Tokens.TypeSize.secondary))
      .foregroundStyle(.secondary)
      // A rule that wraps stays at the leading edge, like the lines around it.
      .multilineTextAlignment(.leading)
      .fixedSize(horizontal: false, vertical: true)
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  /// The apps table, or its empty state.
  private var appsSection: some View {
    Section(Strings.SettingsText.apps) {
      if model.apps.isEmpty {
        Text(Strings.SettingsText.noApps)
          .font(.system(size: Tokens.TypeSize.body))
          .foregroundStyle(.secondary)
          .frame(maxWidth: .infinity, alignment: .center)
          .padding(.vertical, Tokens.Space.xs)
      } else {
        AppsTableHeader()
        ForEach(model.apps) { row in
          SettingsAppRowView(row: row, actions: actions)
        }
      }
    }
  }

  /// The version, the telemetry promise and the two links.
  private var aboutSection: some View {
    Section(Strings.SettingsText.about) {
      LabeledContent(Strings.productName, value: Strings.SettingsText.version(model.version))
      Text(Strings.SettingsText.noTelemetry)
      VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
        HStack(spacing: Tokens.Space.m) {
          Button(Strings.SettingsText.repository, action: actions.openRepository)
            .buttonStyle(.link)
          Button(Strings.SettingsText.reportProblem, action: actions.reportProblem)
            .buttonStyle(.link)
        }
        // The clipboard changes, so the window says it before the click.
        Text(Strings.SettingsText.reportProblemHint)
          .font(.system(size: Tokens.TypeSize.secondary))
          .foregroundStyle(.secondary)
          .fixedSize(horizontal: false, vertical: true)
      }
    }
  }

  // MARK: Helpers

  /// One read-only shortcut row: what it does, and its keys.
  private func shortcut(_ title: String, _ keys: String) -> some View {
    LabeledContent(title) {
      Text(keys).monospacedDigit().textSelection(.enabled)
    }
  }

  /// A binding that shows the model's value and reports a change; the view
  /// never holds state of its own.
  private func binding(_ value: Bool, _ set: @escaping (Bool) -> Void) -> Binding<Bool> {
    Binding(get: { value }, set: set)
  }
}

/// The column titles of the apps table: App, Zoom, "⌘ + belongs to".
///
/// Only ``SettingsView`` uses it; it shares its column widths with
/// ``SettingsAppRowView`` through the tokens.
struct AppsTableHeader: View {
  var body: some View {
    HStack(spacing: Tokens.Space.xs) {
      Text(Strings.SettingsText.columnApp)
        .frame(maxWidth: .infinity, alignment: .leading)
      Text(Strings.SettingsText.columnZoom)
        .frame(width: Tokens.Size.settingsZoomColumn, alignment: .trailing)
      Text(Strings.SettingsText.columnOwner)
        .frame(width: Tokens.Size.settingsOwnerColumn, alignment: .leading)
      Color.clear.frame(width: Tokens.Size.settingsRemoveColumn)
    }
    .font(.system(size: Tokens.TypeSize.secondary, weight: .semibold))
    .foregroundStyle(.secondary)
    .accessibilityHidden(true)
  }
}

/// One app of the Settings table: icon, name, zoom, key owner and "Remove".
///
/// Drawn by ``SettingsView`` for each entry of ``SettingsModel/apps``.
struct SettingsAppRowView: View {
  let row: SettingsAppRow
  let actions: SettingsActions

  var body: some View {
    HStack(spacing: Tokens.Space.xs) {
      HStack(spacing: Tokens.Space.xs) {
        AppIcon(icon: row.icon, size: Tokens.Size.rowIcon)
        AppName(name: row.name, weight: .regular)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      Text(Strings.HUD.percent(row.percent))
        .font(.system(size: Tokens.TypeSize.body).monospacedDigit())
        .frame(width: Tokens.Size.settingsZoomColumn, alignment: .trailing)
      Picker(
        Strings.SettingsText.ownerLabel(row.name),
        selection: Binding(get: { row.keyOwner }, set: { actions.setKeyOwner(row.bundleID, $0) })
      ) {
        ForEach(KeyOwner.allCases, id: \.self) { owner in
          Text(Strings.SettingsText.owner(owner)).tag(owner)
        }
      }
      .labelsHidden()
      .pickerStyle(.menu)
      .frame(width: Tokens.Size.settingsOwnerColumn, alignment: .leading)
      Button(Strings.SettingsText.remove) { actions.removeApp(row.bundleID) }
        .accessibilityLabel(Strings.SettingsText.removeLabel(row.name))
        .frame(width: Tokens.Size.settingsRemoveColumn, alignment: .trailing)
    }
  }
}
