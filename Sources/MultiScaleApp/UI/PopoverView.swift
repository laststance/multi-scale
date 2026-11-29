import AppKit
import MultiScaleCore
import SwiftUI

/// The content of the menu bar popover, 320 pt wide.
///
/// Top to bottom: a missing permission if there is one, the frontmost app and
/// what ⌘ + does in it, the zoomed apps (or the empty state), then recovery
/// and exits. The menu bar item hosts it in a window-style popover, which
/// supplies the material; the gallery draws every state. Every control is
/// reachable from the keyboard in that order and is labelled with its target.
struct PopoverView: View {
  let model: PopoverModel
  var actions = PopoverActions()
  var options = DisplayOptions.current

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      if let problem = model.problem {
        problemSection(problem)
        Hairline(options: options)
      }
      frontmostSection
      Hairline(options: options)
      // When the app in front is the only zoomed one, its row above says it all.
      if model.nothingZoomed || !model.zoomedApps.isEmpty {
        zoomedSection
        Hairline(options: options)
      }
      footer
    }
    .frame(width: Tokens.Size.popoverWidth)
  }

  // MARK: Sections

  /// What stands in the way of zoom, with the button that deals with it.
  private func problemSection(_ problem: PopoverProblem) -> some View {
    HStack(spacing: Tokens.Space.xs) {
      Image(systemName: "exclamationmark.triangle.fill")
        .foregroundStyle(Color.orange)
        .accessibilityHidden(true)
      Text(problem.message)
        .font(.system(size: Tokens.TypeSize.body))
        .fixedSize(horizontal: false, vertical: true)
      Spacer(minLength: Tokens.Space.xs)
      Button(problem.actionTitle) { actions.fix(problem) }
        .keyboardShortcut(.defaultAction)
        .accessibilityLabel(problem.actionLabel)
    }
    .padding(Tokens.Space.s)
  }

  /// The frontmost app: name, stepper, what the keys do, and the owner switch.
  @ViewBuilder private var frontmostSection: some View {
    if let row = model.frontmost {
      // With nothing under the name, the icon sits beside it, not above it.
      HStack(alignment: row.detail.isEmpty && row.ownerActionTitle == nil ? .center : .top, spacing: Tokens.Space.s) {
        AppIcon(icon: row.icon, size: Tokens.Size.frontmostIcon)
        VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
          HStack(spacing: Tokens.Space.xs) {
            AppName(name: row.name, weight: .semibold)
            Spacer(minLength: Tokens.Space.xs)
            ZoomStepper(
              appName: row.name, percent: row.percent, canZoomIn: row.canZoomIn, canZoomOut: row.canZoomOut, zoomInHelp: row.zoomInHelp,
              options: options, zoomIn: { actions.zoomIn(row.target) }, zoomOut: { actions.zoomOut(row.target) })
            // A zoomed app in front is reset here; it has no second row below.
            if row.canReset {
              Button(Strings.Popover.reset) { actions.reset(row.target) }
                .buttonStyle(.link)
                .font(.system(size: Tokens.TypeSize.body))
                .accessibilityLabel(Strings.Popover.resetLabel(row.name))
            }
          }
          // While zoom is paused there is nothing true to say about the keys:
          // the line above the row says why.
          if !row.detail.isEmpty {
            Text(row.detail)
              .font(.system(size: Tokens.TypeSize.secondary))
              .foregroundStyle(.secondary)
              .fixedSize(horizontal: false, vertical: true)
          }
          if let title = row.ownerActionTitle {
            Button(title) { actions.toggleKeyOwner(row.target) }
              .buttonStyle(.link)
              .font(.system(size: Tokens.TypeSize.secondary))
              .accessibilityLabel(row.ownerActionLabel ?? title)
          }
        }
      }
      .padding(Tokens.Space.s)
    } else {
      // No app is in front, for example right after the last window closed.
      Text(Strings.Popover.noFrontmostApp)
        .font(.system(size: Tokens.TypeSize.body))
        .foregroundStyle(.secondary)
        .padding(Tokens.Space.s)
    }
  }

  /// "Zoomed apps" with one row per app, or the empty state.
  private var zoomedSection: some View {
    VStack(alignment: .leading, spacing: Tokens.Space.xxs) {
      Text(model.frontmost?.canReset == true ? Strings.Popover.otherZoomedApps : Strings.Popover.zoomedApps)
        .font(.system(size: Tokens.TypeSize.secondary, weight: .semibold))
        .foregroundStyle(.secondary)
        .accessibilityAddTraits(.isHeader)
      if model.nothingZoomed {
        emptyState
      } else if model.zoomedApps.count > Tokens.Size.popoverVisibleRows {
        // More rows than fit: the list scrolls after six.
        ScrollView(.vertical) { rows }
          .frame(height: Tokens.Size.popoverRow * CGFloat(Tokens.Size.popoverVisibleRows))
      } else {
        rows
      }
    }
    .padding(.horizontal, Tokens.Space.s)
    .padding(.vertical, Tokens.Space.xs)
  }

  /// The zoomed-app rows.
  private var rows: some View {
    VStack(spacing: 0) {
      ForEach(model.zoomedApps) { row in
        ZoomedAppRowView(row: row, actions: actions, options: options)
      }
    }
  }

  /// "Nothing is zoomed" and how to start.
  private var emptyState: some View {
    VStack(spacing: Tokens.Space.xxs) {
      Text(Strings.Popover.nothingZoomed)
        .font(.system(size: Tokens.TypeSize.body))
        .foregroundStyle(.secondary)
      // While a permission is missing the keys do nothing: the hint says so
      // instead of telling the user to press them.
      Text(model.problem.flatMap { $0.pausesZoom ? $0.pausedHint : nil } ?? Strings.Popover.howToStart(key: model.startKey))
        .font(.system(size: Tokens.TypeSize.secondary))
        .foregroundStyle(.secondary)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, Tokens.Space.m)
    .accessibilityElement(children: .combine)
  }

  /// Recovery and exits: "Restore all windows" with its shortcut, then
  /// "Settings…" and "Quit".
  private var footer: some View {
    VStack(spacing: 0) {
      Button(action: actions.restoreAll) {
        HStack {
          Text(Strings.Popover.restoreAllWindows)
          Spacer()
          // A shortcut that does nothing is not named.
          if model.restoreKeyWorks {
            Text(Strings.Keys.restoreAll)
              .foregroundStyle(.secondary)
              .accessibilityHidden(true)
          }
        }
        .contentShape(Rectangle())
      }
      .buttonStyle(.plain)
      .font(.system(size: Tokens.TypeSize.body))
      .padding(.vertical, Tokens.Space.xs)
      .accessibilityLabel(Strings.Popover.restoreAllWindows)
      HStack {
        Button(Strings.Popover.settings, action: actions.openSettings)
          .buttonStyle(.plain)
          .keyboardShortcut(",", modifiers: .command)
        Spacer()
        Button(Strings.Popover.quit, action: actions.quit)
          .buttonStyle(.plain)
          .keyboardShortcut("q", modifiers: .command)
      }
      .font(.system(size: Tokens.TypeSize.body))
      .padding(.vertical, Tokens.Space.xs)
    }
    .padding(.horizontal, Tokens.Space.s)
    .padding(.vertical, Tokens.Space.xxs)
  }
}

/// One zoomed app: icon, name, stepper and "Reset".
///
/// Drawn by ``PopoverView`` for each entry of ``PopoverModel/zoomedApps``.
struct ZoomedAppRowView: View {
  let row: ZoomedAppRow
  let actions: PopoverActions
  let options: DisplayOptions

  var body: some View {
    HStack(spacing: Tokens.Space.xs) {
      AppIcon(icon: row.icon, size: Tokens.Size.rowIcon)
      AppName(name: row.name, weight: .regular)
      Spacer(minLength: Tokens.Space.xs)
      ZoomStepper(
        appName: row.name, percent: row.percent, canZoomIn: row.canZoomIn, canZoomOut: row.canZoomOut, zoomInHelp: row.zoomInHelp,
        options: options, zoomIn: { actions.zoomIn(row.target) }, zoomOut: { actions.zoomOut(row.target) })
      Button(Strings.Popover.reset) { actions.reset(row.target) }
        .buttonStyle(.link)
        .font(.system(size: Tokens.TypeSize.body))
        .accessibilityLabel(Strings.Popover.resetLabel(row.name))
    }
    .frame(height: Tokens.Size.popoverRow)
  }
}

/// The three-segment stepper `[− 125% +]`, 28 pt high.
///
/// Used by the popover's frontmost row and its zoomed-app rows. Minus is
/// disabled at 100%; plus is disabled at the app's largest zoom and then shows
/// why as its tooltip. VoiceOver reads each segment with its target.
struct ZoomStepper: View {
  let appName: String
  let percent: Int
  let canZoomIn: Bool
  let canZoomOut: Bool
  let zoomInHelp: String?
  let options: DisplayOptions
  let zoomIn: () -> Void
  let zoomOut: () -> Void

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: Tokens.Radius.control, style: .continuous)
    HStack(spacing: 0) {
      segment(symbol: "minus", label: Strings.Popover.zoomOutLabel(appName), enabled: canZoomOut, action: zoomOut)
      divider
      Text(Strings.HUD.percent(percent))
        .font(.system(size: Tokens.TypeSize.body).monospacedDigit())
        .frame(minWidth: Tokens.Size.stepperValue)
        .padding(.horizontal, Tokens.Space.hair)
        .accessibilityLabel(Strings.HUD.percent(percent))
      divider
      segment(symbol: "plus", label: Strings.Popover.zoomInLabel(appName), enabled: canZoomIn, action: zoomIn)
        .help(canZoomIn ? String() : (zoomInHelp ?? String()))
    }
    .frame(height: Tokens.Size.stepperHeight)
    .background(shape.fill(Color(nsColor: .controlBackgroundColor)))
    .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: options.separatorWidth))
    .fixedSize()
    .accessibilityElement(children: .contain)
  }

  /// A vertical line between two segments.
  private var divider: some View {
    Rectangle()
      .fill(Color(nsColor: .separatorColor))
      .frame(width: options.separatorWidth)
      .accessibilityHidden(true)
  }

  /// One end segment: a symbol button.
  private func segment(symbol: String, label: String, enabled: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: Tokens.TypeSize.secondary, weight: .semibold))
        .frame(width: Tokens.Size.stepperSegment, height: Tokens.Size.stepperHeight)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .foregroundStyle(enabled ? Color.primary : Color(nsColor: .tertiaryLabelColor))
    .disabled(!enabled)
    .accessibilityLabel(label)
  }
}

/// An app icon at a given size, or the generic application icon.
///
/// Shared by the popover and the Settings table.
struct AppIcon: View {
  let icon: NSImage?
  let size: CGFloat

  var body: some View {
    Image(nsImage: NSImage.appIcon(icon))
      .resizable()
      .interpolation(.high)
      .frame(width: size, height: size)
      .accessibilityHidden(true)
  }
}

/// An app name on one line, truncated in the middle, with the full name as
/// its tooltip.
///
/// Shared by the popover and the Settings table, because long names must
/// truncate the same way everywhere.
struct AppName: View {
  let name: String
  let weight: Font.Weight

  var body: some View {
    Text(name)
      .font(.system(size: Tokens.TypeSize.body, weight: weight))
      .lineLimit(1)
      .truncationMode(.middle)
      .help(name)
  }
}
