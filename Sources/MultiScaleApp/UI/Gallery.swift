import AppKit
import MultiScaleCore
import SwiftUI

/// The gallery: draws every surface in every state to PNG files.
///
/// A developer command (`multi-scale gallery <folder>`), called from
/// `main.swift`. It renders each state of the spec's "State coverage" table
/// with fixed sample data in four appearances (Light, Dark, Increase Contrast,
/// Reduce Transparency) and writes `<surface>-<state>-<appearance>.png` at 2x.
/// Nothing is shown on screen and no system setting is touched: each view is
/// hosted in a window that is never ordered front, the appearance is set on
/// that window, and the display options come from ``DisplayOptions/override``.
@MainActor
enum Gallery {
  /// Renders everything into `directory` and exits: 0 when every file was
  /// written, 1 with a message on standard error otherwise.
  nonisolated static func run(directory: String) -> Never {
    let status = MainActor.assumeIsolated { renderAll(into: directory) }
    exit(status)
  }

  /// Renders every shot in every appearance.
  ///
  /// - Returns: The process exit status.
  private static func renderAll(into directory: String) -> Int32 {
    let folder = URL(fileURLWithPath: directory, isDirectory: true)
    do {
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    } catch {
      fail("cannot create \(folder.path): \(error.localizedDescription)")
      return 1
    }
    // AppKit controls need the shared application, but it is never run and
    // never activated, so no Dock icon or menu appears.
    let app = NSApplication.shared
    app.setActivationPolicy(.prohibited)

    var failures = 0
    for appearance in GalleryAppearance.all {
      DisplayOptions.override = appearance.options
      for shot in GalleryShots.all {
        let url = folder.appendingPathComponent("\(shot.surface)-\(shot.state)-\(appearance.name).png")
        guard let png = render(shot, in: appearance) else {
          fail("could not render \(url.lastPathComponent)")
          failures += 1
          continue
        }
        do {
          try png.write(to: url)
          print(url.path)
        } catch {
          fail("could not write \(url.path): \(error.localizedDescription)")
          failures += 1
        }
      }
    }
    DisplayOptions.override = nil
    return failures == 0 ? 0 : 1
  }

  /// Draws one shot in one appearance and returns it as PNG data.
  ///
  /// Materials do not render in a window that is not on screen, so every
  /// surface is drawn over a plain backdrop (light grey for the light
  /// appearances, mid-grey for the dark ones). Translucent surfaces such as
  /// the HUD then stay legible, and their hairline shows where they end.
  /// Popovers and windows get an opaque window background in place of the
  /// system chrome they have on screen. The window is never key, so switches
  /// and the default button draw as in a window in the background: grey
  /// switches, and no filled default button.
  private static func render(_ shot: GalleryShot, in appearance: GalleryAppearance) -> Data? {
    let surface = shot.make()
    let framed = AnyView(
      chromed(surface, chrome: shot.chrome)
        .padding(Tokens.Space.xl)
        .background(Color(nsColor: appearance.backdrop))
        .fixedSize())

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.borderless], backing: .buffered, defer: false)
    window.appearance = appearance.appearance
    window.isReleasedWhenClosed = false
    let hosting = NSHostingView(rootView: framed)
    window.contentView = hosting
    let size = hosting.fittingSize
    guard size.width > 0, size.height > 0 else { return nil }
    window.setContentSize(size)
    hosting.frame = NSRect(origin: .zero, size: size)
    hosting.layoutSubtreeIfNeeded()
    // Let SwiftUI finish its first update pass before drawing.
    RunLoop.current.run(until: Date().addingTimeInterval(0.05))
    hosting.layoutSubtreeIfNeeded()

    let rep = bitmap(for: hosting)
    appearance.appearance.performAsCurrentDrawingAppearance {
      hosting.cacheDisplay(in: hosting.bounds, to: rep)
    }
    window.close()
    return rep.representation(using: .png, properties: [:])
  }

  /// A bitmap for the view at exactly 2x, whatever the scale of the screen
  /// the offscreen window was assigned to.
  private static func bitmap(for view: NSView) -> NSBitmapImageRep {
    let bounds = view.bounds
    // The view's own rep matches the window's backing scale; use it when that
    // is already 2x.
    if let rep = view.bitmapImageRepForCachingDisplay(in: bounds), rep.pixelsWide == Int(bounds.width * 2) {
      return rep
    }
    let rep = NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2), bitsPerSample: 8, samplesPerPixel: 4,
      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    rep.size = bounds.size
    return rep
  }

  /// Puts a surface in the stand-in for the chrome it has on screen.
  private static func chromed(_ surface: AnyView, chrome: GalleryShot.Chrome) -> AnyView {
    switch chrome {
    case .floating:
      // The HUD and notices draw their own background.
      return surface
    case .panel:
      let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
      return AnyView(
        surface
          .background(Color(nsColor: .windowBackgroundColor))
          .clipShape(shape)
          .overlay(shape.strokeBorder(Color(nsColor: .separatorColor), lineWidth: DisplayOptions.current.separatorWidth)))
    }
  }

  /// Writes one line to standard error.
  private static func fail(_ message: String) {
    FileHandle.standardError.write(Data("multi-scale gallery: \(message)\n".utf8))
  }
}

/// One appearance of the gallery: an `NSAppearance`, the display options and
/// the backdrop drawn behind every surface.
///
/// Reduce Transparency is drawn in the dark appearance, because that is where
/// the HUD's opaque fallback differs most from its material.
struct GalleryAppearance {
  let name: String
  let appearance: NSAppearance
  let options: DisplayOptions
  let backdrop: NSColor

  /// The four appearances every surface is checked in before release.
  static var all: [GalleryAppearance] {
    let plain = DisplayOptions(reduceTransparency: false, increaseContrast: false, reduceMotion: false)
    var contrast = plain
    contrast.increaseContrast = true
    var opaque = plain
    opaque.reduceTransparency = true
    let light = NSColor(white: 0.86, alpha: 1)
    let dark = NSColor(white: 0.42, alpha: 1)
    return [
      GalleryAppearance(name: "light", appearance: NSAppearance(named: .aqua)!, options: plain, backdrop: light),
      GalleryAppearance(name: "dark", appearance: NSAppearance(named: .darkAqua)!, options: plain, backdrop: dark),
      GalleryAppearance(
        name: "increase-contrast", appearance: NSAppearance(named: .accessibilityHighContrastAqua)!, options: contrast, backdrop: light),
      GalleryAppearance(name: "reduce-transparency", appearance: NSAppearance(named: .darkAqua)!, options: opaque, backdrop: dark),
    ]
  }
}

/// One state of one surface.
struct GalleryShot {
  /// What stands in for the surface's on-screen chrome.
  enum Chrome {
    /// The surface draws its own background (HUD, notices).
    case floating
    /// A popover or window: drawn on an opaque window background.
    case panel
  }

  let surface: String
  let state: String
  let chrome: Chrome
  /// Builds the view. Called after the appearance's display options are set,
  /// so views that read ``DisplayOptions/current`` see them.
  let make: () -> AnyView
}

/// The fixed sample data and the list of every shot.
///
/// The names and numbers follow the spec's examples (Homebrew at 125%,
/// Safari keeping ⌘ +), so the pictures can be compared with its text.
@MainActor
enum GalleryShots {
  // MARK: Sample apps

  static let homebrew = AppRef(id: "sh.brew.homebrew-app", pid: 501)
  static let safari = AppRef(id: "com.apple.Safari", pid: 502)
  static let activity = AppRef(id: "com.apple.ActivityMonitor", pid: 503)
  static let finder = AppRef(id: "com.apple.finder", pid: 504)

  /// The icon of an installed app, or `nil` (the generic icon) when the app
  /// is not installed.
  static func icon(_ bundleID: String) -> NSImage? {
    guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }
    return NSWorkspace.shared.icon(forFile: url.path)
  }

  /// A zoomed-app row of the popover.
  static func zoomed(_ target: AppRef, _ name: String, _ percent: Int, largest: Bool = false) -> ZoomedAppRow {
    ZoomedAppRow(
      target: target, name: name, icon: icon(target.id), percent: percent, canZoomIn: !largest, canZoomOut: percent > ZoomSteps.base,
      zoomInHelp: largest ? Strings.Popover.largestTooltip(name) : nil)
  }

  // MARK: Shots

  /// Every shot, surface by surface.
  static var all: [GalleryShot] { hud + popover + setup + settings + notices }

  /// The HUD: steps, the fitted maximum, the takeover and every one-line variant.
  static var hud: [GalleryShot] {
    let brew = "Homebrew"
    let cases: [(String, Int?, HUDModel.Kind, String)] = [
      ("steps", 125, .steps, brew),
      ("steps-base", 100, .steps, brew),
      ("fitted-maximum", 148, .fittedMaximum, brew),
      ("takeover", 125, .takeover, brew),
      ("at-largest", 148, .line(Strings.HUD.atLargest(brew)), brew),
      ("window-too-large", 100, .line(Strings.HUD.windowTooLarge(brew)), brew),
      ("at-largest-step", 175, .line(Strings.HUD.atLargestStep(brew)), brew),
      ("full-screen", nil, .line(Strings.HUD.fullScreen(brew)), brew),
      ("full-screen-turned-off", nil, .line(Strings.HUD.fullScreenTurnedOff(brew)), brew),
      ("not-available", nil, .line(Strings.HUD.notAvailable), brew),
      ("blocked", nil, .line(Strings.HUD.blocked), brew),
      ("capture-ended", nil, .line(Strings.HUD.captureEnded), brew),
      ("not-responding", nil, .line(Strings.HUD.notResponding(brew)), brew),
      ("size-still-owed", nil, .line(Strings.HUD.sizeStillOwed(brew)), brew),
      ("displays-changing", 100, .line(Strings.HUD.displaysChanging), brew),
      ("self-zoom-hint", nil, .line(Strings.HUD.selfZoomHint("Safari")), "Safari"),
      ("too-many-levels", nil, .line(Strings.HUD.tooManyLevels(2)), brew),
      ("needs-permissions", nil, .line(Strings.HUD.needsPermissions), brew),
      ("keys-not-followed", nil, .line(Strings.HUD.keysNotFollowed), brew),
      ("unexpected", nil, .line(Strings.HUD.unexpected), brew),
      ("record-out-of-reach", nil, .line(Strings.HUD.recordOutOfReach), brew),
    ]
    return cases.map { state, percent, kind, name in
      GalleryShot(surface: "hud", state: state, chrome: .floating) {
        let target = name == "Safari" ? safari : homebrew
        return AnyView(HUDView(model: HUDModel(appName: name, icon: icon(target.id), percent: percent, kind: kind)))
      }
    }
  }

  /// The popover: success, empty, both problems, the largest zoom, full
  /// screen, unread menus, a scrolling list, no frontmost app and a long name.
  static var popover: [GalleryShot] {
    let safariFront = FrontmostRow(
      target: safari, name: "Safari", icon: icon(safari.id), percent: 100, detail: Strings.Popover.appKeepsKey("Safari"),
      ownerActionTitle: Strings.Popover.takeKeyHere, canZoomIn: true, canZoomOut: false,
      ownerActionLabel: Strings.Popover.takeKeyLabel("Safari"))
    let finderFront = FrontmostRow(
      target: finder, name: "Finder", icon: icon(finder.id), percent: 100, detail: Strings.Popover.toolTakesKey("Finder"),
      ownerActionTitle: Strings.Popover.giveKeyBack, canZoomIn: true, canZoomOut: false,
      ownerActionLabel: Strings.Popover.giveKeyBackLabel("Finder"))
    // While a permission is missing no stepper works.
    var pausedFront = finderFront
    pausedFront.canZoomIn = false
    pausedFront.detail = ""
    pausedFront.ownerActionTitle = nil
    let homebrewFront = FrontmostRow(
      target: homebrew, name: "Homebrew", icon: icon(homebrew.id), percent: 148, detail: Strings.Popover.toolTakesKey("Homebrew"),
      // As the popover itself: at a fitted maximum the button stays (see ``Interface``).
      ownerActionTitle: Strings.Popover.giveKeyBack, canZoomIn: true, canZoomOut: true,
      canReset: true, ownerActionLabel: Strings.Popover.giveKeyBackLabel("Homebrew"))
    let fullScreenFront = FrontmostRow(
      target: homebrew, name: "Homebrew", icon: icon(homebrew.id), percent: 100, detail: Strings.Popover.appInFullScreen("Homebrew"),
      ownerActionTitle: nil, canZoomIn: false, canZoomOut: false, zoomInHelp: Strings.HUD.fullScreen("Homebrew"))
    let unreadFront = FrontmostRow(
      target: activity, name: "Activity Monitor", icon: icon(activity.id), percent: 100, detail: Strings.Popover.menusNotReadYet("Activity Monitor"),
      ownerActionTitle: nil, canZoomIn: true, canZoomOut: false)
    let longName = "Extraordinarily Long Application Name That Keeps Going Pro"
    let longFront = FrontmostRow(
      target: AppRef(id: "com.example.long", pid: 600), name: longName, icon: nil, percent: 110,
      detail: Strings.Popover.toolTakesKey(longName), ownerActionTitle: Strings.Popover.giveKeyBack, canZoomIn: true, canZoomOut: true,
      canReset: true, ownerActionLabel: Strings.Popover.giveKeyBackLabel(longName))
    let twoApps = [zoomed(homebrew, "Homebrew", 125), zoomed(activity, "Activity Monitor", 150)]
    let manyNames = ["Homebrew", "Activity Monitor", "Calendar", "Notes", "Preview", "TextEdit", "Terminal", "Mail"]
    let manyIDs = [
      homebrew.id, activity.id, "com.apple.iCal", "com.apple.Notes", "com.apple.Preview", "com.apple.TextEdit", "com.apple.Terminal", "com.apple.mail",
    ]
    let many = manyNames.enumerated().map { index, name in
      zoomed(AppRef(id: manyIDs[index], pid: Int32(700 + index)), name, ZoomSteps.all[1 + index % 4])
    }

    let cases: [(String, PopoverModel)] = [
      ("success", PopoverModel(problem: nil, frontmost: safariFront, zoomedApps: twoApps)),
      ("empty", PopoverModel(problem: nil, frontmost: finderFront, zoomedApps: [])),
      ("empty-app-keeps-key", PopoverModel(problem: nil, frontmost: safariFront, zoomedApps: [], startKey: Strings.Keys.alwaysZoomIn)),
      ("screen-recording-off", PopoverModel(problem: .screenRecordingOff, frontmost: pausedFront, zoomedApps: [])),
      // Without Accessibility macOS delivers no keys to the tool: the footer does not name the restore key.
      ("accessibility-off", PopoverModel(problem: .accessibilityOff, frontmost: pausedFront, zoomedApps: [], restoreKeyWorks: false)),
      // Both permissions are granted and the event tap is off: no key reaches the tool, the restore key neither.
      ("keys-not-followed", PopoverModel(problem: .keysNotFollowed, frontmost: pausedFront, zoomedApps: [], restoreKeyWorks: false)),
      ("windows-away", PopoverModel(problem: .windowsAway, frontmost: safariFront, zoomedApps: twoApps)),
      // The same while macOS delivers no keys to the tool: the footer does not name the restore key.
      ("windows-away-no-restore-key", PopoverModel(problem: .windowsAway, frontmost: safariFront, zoomedApps: twoApps, restoreKeyWorks: false)),
      // The app in front is zoomed: it has its row above and is not listed again.
      ("largest-zoom", PopoverModel(problem: nil, frontmost: homebrewFront, zoomedApps: [zoomed(activity, "Activity Monitor", 175, largest: true)])),
      ("frontmost-only", PopoverModel(problem: nil, frontmost: homebrewFront, zoomedApps: [])),
      ("full-screen", PopoverModel(problem: nil, frontmost: fullScreenFront, zoomedApps: [zoomed(activity, "Activity Monitor", 150)])),
      // Activity Monitor is in front here, so it is not in the list below as well.
      ("menus-not-read", PopoverModel(problem: nil, frontmost: unreadFront, zoomedApps: [zoomed(homebrew, "Homebrew", 125)])),
      ("many-apps", PopoverModel(problem: nil, frontmost: safariFront, zoomedApps: many)),
      ("no-frontmost", PopoverModel(problem: nil, frontmost: nil, zoomedApps: twoApps)),
      (
        "long-name",
        PopoverModel(problem: nil, frontmost: longFront, zoomedApps: [zoomed(AppRef(id: "com.example.long2", pid: 601), longName + " Helper", 125)])
      ),
    ]
    return cases.map { state, model in
      GalleryShot(surface: "popover", state: state, chrome: .panel) { AnyView(PopoverView(model: model)) }
    }
  }

  /// The setup window: every row state and every demo moment.
  static var setup: [GalleryShot] {
    let accessibilityCommand = Strings.Setup.resetCommand(service: "Accessibility")
    let captureCommand = Strings.Setup.resetCommand(service: "ScreenCapture")
    let cases: [(String, SetupModel)] = [
      ("empty", SetupModel(accessibility: .notGranted, screenRecording: .notGranted)),
      ("waiting", SetupModel(accessibility: .waiting, screenRecording: .notGranted)),
      ("one-granted", SetupModel(accessibility: .granted, screenRecording: .notGranted)),
      ("restart-needed", SetupModel(accessibility: .granted, screenRecording: .restartNeeded)),
      ("still-waiting", SetupModel(accessibility: .granted, screenRecording: .stillWaiting(command: captureCommand))),
      (
        "still-waiting-both",
        SetupModel(accessibility: .stillWaiting(command: accessibilityCommand), screenRecording: .stillWaiting(command: captureCommand))
      ),
      ("demo-before", SetupModel(accessibility: .granted, screenRecording: .granted, phase: .demo(.before))),
      ("demo-after", SetupModel(accessibility: .granted, screenRecording: .granted, phase: .demo(.after))),
      ("demo-failed", SetupModel(accessibility: .granted, screenRecording: .granted, phase: .demo(.failed(code: "MS3001")))),
      ("demo-not-put-back", SetupModel(accessibility: .granted, screenRecording: .granted, phase: .demo(.notPutBack))),
    ]
    return cases.map { state, model in
      GalleryShot(surface: "setup", state: state, chrome: .panel) { AnyView(SetupView(model: model)) }
    }
  }

  /// Settings with its apps table, and with the table's empty state.
  static var settings: [GalleryShot] {
    let apps = [
      SettingsAppRow(bundleID: homebrew.id, name: "Homebrew", icon: icon(homebrew.id), percent: 125, keyOwner: .automatic),
      SettingsAppRow(bundleID: activity.id, name: "Activity Monitor", icon: icon(activity.id), percent: 150, keyOwner: .tool),
      SettingsAppRow(bundleID: safari.id, name: "Safari", icon: icon(safari.id), percent: 100, keyOwner: .app),
    ]
    let base = SettingsModel(
      launchAtLogin: true, showHUD: true, showHint: true, keepPointerSpeed: true, apps: apps, version: MultiScaleVersion.current)
    var empty = base
    empty.apps = []
    empty.launchAtLogin = false
    // A development build cannot be a login item.
    var development = empty
    development.launchAtLoginAvailable = false
    // macOS holds the login item back until the user allows it.
    // The switch is on: the registration is made and waits for the user's yes.
    var approval = empty
    approval.launchAtLogin = true
    approval.launchAtLoginNeedsApproval = true
    // A change of the login item that macOS refused is told beside the switch.
    var refused = empty
    refused.launchAtLoginError = "The operation couldn\u{2019}t be completed. (SMAppService error 1.)"
    let cases: [(String, SettingsModel)] = [
      ("apps", base), ("empty", empty), ("development-build", development), ("login-item-approval", approval), ("login-item-refused", refused),
    ]
    return cases.map { state, model in
      GalleryShot(surface: "settings", state: state, chrome: .panel) { AnyView(SettingsView(model: model)) }
    }
  }

  /// The notices: after an unclean exit, a full restore, a partial one, a
  /// record that could not be written, one that was out of reach at the
  /// start, and a restore that failed after a quit the user chose.
  static var notices: [GalleryShot] {
    let cases: [(String, NoticeContent)] = [
      ("unexpected-quit", NoticeContent(text: Strings.Notices.unexpectedQuit, detail: nil, action: nil, isSticky: false)),
      ("restored", NoticeContent(text: Strings.HUD.partialRestore(restored: 3, total: 3), detail: nil, action: nil, isSticky: false)),
      (
        "partial-restore",
        NoticeContent(
          text: Strings.Notices.partialRestore(restored: 2, total: 3, app: "Homebrew", title: "Untitled"), detail: Strings.Notices.lookOnFirstDesktop,
          action: Strings.Notices.tryAgain, isSticky: true)
      ),
      // Every window is where it belongs, and the record of it could not be written.
      (
        "record-not-saved",
        NoticeContent(text: Strings.Notices.recordNotSaved, detail: Strings.Notices.recordNotSavedDetail, action: nil, isSticky: true)
      ),
      // The record was out of reach at the start: its folder went away with its disk.
      (
        "record-out-of-reach",
        NoticeContent(text: Strings.Notices.recordUnreadable, detail: Strings.Notices.recordOutOfReachDetail, action: nil, isSticky: true)
      ),
      // The run after a quit could not put the windows back: no word of an unexpected end.
      (
        "restore-failed",
        NoticeContent(
          text: Strings.Notices.restoreFailed(afterCrash: false), detail: Strings.Notices.restoreFailedDetail(.accessibilityNotGranted),
          action: nil, isSticky: true)
      ),
    ]
    return cases.map { state, content in
      GalleryShot(surface: "notice", state: state, chrome: .floating) {
        // The same view the presenter puts on screen, measured the same way.
        NoticeView(content: content).sized
      }
    }
  }
}
