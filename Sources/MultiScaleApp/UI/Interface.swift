import AppKit
import Carbon.HIToolbox
import MultiScaleCore

/// Everything of the agent that touches the screen or the input: the
/// presenter, the event tap, the observers, the HUD, the menu bar item, and
/// the setup and Settings windows.
///
/// It is created before the engine starts, because the engine needs the
/// presenter and the pointer bridge as ports. It holds no zoom state of its
/// own: it keeps the engine's last snapshot and prepares from it what the
/// event tap reads without waiting (decision R1).
final class Interface {
  private let runtime: AgentRuntime
  private let observer: SystemObserver
  private let presenter = Presenter()
  private let board = BridgeBoard()
  private let tap: EventTap
  private let menus = MenuScanner()
  private let heartbeat: Heartbeat

  /// Prepares the levels for the pointer bridge.
  private let worldQueue = DispatchQueue(label: "io.laststance.multi-scale.world", qos: .userInitiated)
  /// Runs while a level exists. Touched on `worldQueue` only.
  private var worldTimer: DispatchSourceTimer?
  /// How often the windows on the levels' displays are listed again (decision R3).
  private static let worldInterval: TimeInterval = 0.25

  // Main thread only.
  private let cursor = DrawnCursor()
  private let hud = HUDPresenter()
  private var statusItem: StatusItemController?
  private var setup: SetupWindowController?
  private var settingsWindow: SettingsWindowController?
  /// The app that was last in front, other than the tool itself.
  private var lastExternalApp: AppIdentity?

  private let lock = NSLock()
  // Guarded by `lock`.
  private var snapshot = ZoomSnapshot()
  private var settings = Settings()
  private var worldRefreshPending = false
  private var pendingCursor: BridgeOutput.Cursor?
  private var cursorScheduled = false
  /// Apps whose front window was in native full screen when last looked at.
  private var fullScreenApps: Set<Int32> = []

  /// `MULTI_SCALE_ONLY=<bundle id>` leaves the keys of every other app alone. For live tests.
  private let onlyApp = ProcessInfo.processInfo.environment["MULTI_SCALE_ONLY"]
  /// `MULTI_SCALE_NO_SETUP=1` keeps the setup window closed. For live tests.
  private let noSetup = ProcessInfo.processInfo.environment["MULTI_SCALE_NO_SETUP"] == "1"

  init(runtime: AgentRuntime) {
    self.runtime = runtime
    observer = SystemObserver(runtime: runtime)
    tap = EventTap(board: board)
    heartbeat = Heartbeat(runtime: runtime, tapIsEnabled: { [tap] in tap.isEnabled })

    runtime.presentation = presenter
    runtime.pointer = tap
    // What `status` and `doctor` say is what a zoom would find: the same
    // question, which creates the tap or switches it on again when it can.
    runtime.tapIsEnabled = { [tap] in tap.isRunning }
    runtime.onSnapshot = { [weak self] snapshot in self?.snapshotChanged(snapshot) }
    runtime.onReply = { [weak self] result, action, pid, plainKey in self?.replied(result, action, target: pid, plainKey: plainKey) }
    runtime.onNotices = { [weak self] notices in self?.show(notices) }

    presenter.onCaptureEnded = { [weak self] key in self?.captureEnded(key) }
    presenter.onChange = { [weak self] in self?.refreshWorldSoon() }
    tap.onCommand = { [weak self] command, plainKey in self?.run(command, plainKey: plainKey) }
    tap.onSelfZoomHint = { [weak self] in DispatchQueue.main.async { self?.showSelfZoomHint() } }
    tap.onPlainZoomKey = { [weak self] in DispatchQueue.main.async { self?.renewMenuReading() } }
    tap.onCursor = { [weak self] cursor in self?.cursorChanged(cursor) }
    menus.onReading = { [weak self] _, _ in
      DispatchQueue.main.async {
        self?.refreshShortcuts()
        // An open popover says what the keys do right now.
        self?.statusItem?.refresh()
      }
    }
  }

  /// Starts the parts that need the main run loop. Called once, after the
  /// engine has started.
  func start() {
    observer.start()

    // The keyboard layout is read here and again whenever the input source changes.
    tap.keys.refresh()
    DistributedNotificationCenter.default().addObserver(
      forName: Notification.Name(kTISNotifySelectedKeyboardInputSourceChanged as String), object: nil, queue: .main
    ) { [weak self] _ in self?.tap.keys.refresh() }
    startTapIfNeeded()
    // Which of the tool's own windows has the keys decides what the zoom
    // keys do while the demo is open.
    for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.refreshShortcuts() }
    }

    let item = StatusItemController()
    item.makeModel = { [weak self] in self?.popoverModel() ?? PopoverModel(problem: nil, frontmost: nil, zoomedApps: []) }
    item.actions = popoverActions()
    statusItem = item

    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
    ) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
      self?.appActivated(app)
    }
    if let front = NSWorkspace.shared.frontmostApplication { appActivated(front) }

    // Increase Contrast, Reduce Transparency and Reduce Motion change how the
    // tool's surfaces are drawn: an open popover is drawn again at once. The
    // setup window polls, and the Settings form follows the system by itself.
    NSWorkspace.shared.notificationCenter.addObserver(
      forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.statusItem?.refresh() }

    // The settings are the engine's; they are read on its queue.
    runtime.engineQueue.async { [self] in
      let current = runtime.engine.currentSettings
      lock.lock()
      settings = current
      lock.unlock()
      DispatchQueue.main.async { [self] in
        refreshStatusItem()
        let permitted = AXIsProcessTrusted() && CGPreflightScreenCaptureAccess()
        if !noSetup, !current.setupCompleted || !permitted { showSetup() }
      }
    }
  }

  /// Creates the event tap once Accessibility allows it, and never before
  /// (``EventTap/startIfNeeded()``). Called at the start and after every grant.
  private func startTapIfNeeded() {
    tap.startIfNeeded()
  }

  private func state() -> (snapshot: ZoomSnapshot, settings: Settings) {
    lock.lock()
    defer { lock.unlock() }
    return (snapshot, settings)
  }

  /// Changes the settings on the engine's queue. The engine publishes the change.
  private func edit(_ change: @escaping (inout Settings) -> Void) {
    runtime.engineQueue.async { [runtime] in runtime.engine.updateSettings(change) }
  }

  // MARK: From the engine

  /// Takes the engine's new state. Called on the engine queue.
  private func snapshotChanged(_ snapshot: ZoomSnapshot) {
    let current = runtime.engine.currentSettings
    lock.lock()
    self.snapshot = snapshot
    settings = current
    lock.unlock()
    observer.update(snapshot)
    // Clicks on a still are held from this moment, not from the next refresh of the levels.
    board.hold(snapshot.covered)
    // A level that lost a member is not presented again, so the pictures are told here.
    presenter.sync(snapshot.levels)
    // Watched from the moment a window is on record as on its way, which is
    // before the first one moves, until none is away any more: an agent that
    // hangs in the middle of its first step must be ended and restored after too.
    heartbeat.update(zoomed: !snapshot.apps.isEmpty || snapshot.hasWindowsAway)
    refreshWorldSoon()
    DispatchQueue.main.async { [self] in
      refreshShortcuts()
      refreshStatusItem()
      settingsWindow?.refresh()
      // No window is owed its place any more, whoever put the last one back
      // (a reset of one app does, without a report of a restore): a notice
      // that still offers "Try again" goes. Left up and pressed later, it
      // would reset every app that was zoomed since.
      if !snapshot.hasUnresolvedWindows { NoticePresenter.shared.retireActionNotice() }
    }
  }

  /// A level's capture ended by itself. Called off the main thread.
  ///
  /// When Screen Recording was switched off, every level has lost its
  /// picture, not only the one that reported it: all windows go back in one
  /// restore, and the user is told once.
  private func captureEnded(_ key: LevelKey) {
    guard !CGPreflightScreenCaptureAccess() else {
      runtime.send(.captureFailed(key))
      return
    }
    runtime.restoreAll(retry: false) { [weak self] report, _, _ in
      // An incomplete restore is told by its own notice. Every level reports
      // the loss, and only the first of these restores has windows to put back.
      guard report.isComplete, report.total > 0 else { return }
      DispatchQueue.main.async {
        self?.hud.show(
          HUDModel(appName: Strings.productName, icon: NSApp.applicationIconImage, percent: nil, kind: .line(Strings.HUD.captureEnded)),
          over: nil)
        self?.refreshStatusItem()
      }
    }
  }

  /// Shows the HUD for the result of a zoom command. Main thread.
  ///
  /// - Parameters:
  ///   - target: The process the command was for, when it named one.
  ///   - plainKey: Whether the step began with a plain key the tool took.
  private func replied(_ result: Result<ZoomOutcome, MSFailure>, _ action: ZoomAction, target: Int32?, plainKey: Bool) {
    let (snapshot, settings) = state()
    switch result {
    case .success(let outcome):
      let app = outcome.app
      if app.pid == getpid() { setup?.zoomReplied(result) }
      guard settings.showHUD else { return }
      var kind: HUDModel.Kind = outcome.isFittedMaximum ? .fittedMaximum : .steps
      var giveBack: (() -> Void)?
      let known = settings.apps[app.bundleID]
      if plainKey, action == .zoomIn, outcome.appliedPercent > ZoomSteps.base, app.pid != getpid(), known?.takeoverNoticeShown != true,
        (known?.keyOwner ?? .automatic) == .automatic
      {
        // The first time the tool takes Command-plus in this app: it says so, once, and offers the way back.
        kind = .takeover
        edit { $0.update(app.bundleID, name: app.name) { $0.takeoverNoticeShown = true } }
        // "Give it back" returns the key and undoes the step the key just
        // made: the user wanted the app's own Command-plus, not this zoom.
        // A zoom the app already had stays.
        let before = outcome.previousPercent
        giveBack = { [weak self] in
          self?.edit { $0.update(app.bundleID, name: app.name) { $0.keyOwner = .app } }
          // A fitted percentage (148) is asked for by its step (150).
          self?.runtime.submit(.pid(app.pid), before > ZoomSteps.base ? .percent(ZoomSteps.step(asking: before)) : .reset)
        }
      }
      hud.show(
        HUDModel(appName: app.name, icon: Self.icon(of: app.pid), percent: outcome.appliedPercent, kind: kind),
        over: Self.frontWindowFrame(of: app.pid, snapshot), giveBack: giveBack)

    case .failure(let failure):
      // A failed zoom of the demo window is told in the demo itself.
      if setup?.isDemo == true, NSWorkspace.shared.frontmostApplication?.processIdentifier == getpid() { setup?.zoomReplied(result) }
      // The app the command was for, not whichever app happens to be in front.
      let app = target.flatMap { NSRunningApplication(processIdentifier: $0) }.flatMap(WorkspaceApps.identity) ?? lastExternalApp
      showFailure(failure, for: app)
    }
  }

  /// Says why a zoom was refused, or which windows a failure left away.
  ///
  /// - Parameter app: The app the failure is about.
  private func showFailure(_ failure: MSFailure, for app: AppIdentity?) {
    // Windows that are still away come first, whatever the failure was: the
    // notice names them and stays until the user has dealt with it.
    if let report = failure.restore, !report.isComplete {
      NoticePresenter.shared.showRestoreNotice(report, afterCrash: false) { [weak self] retry in
        // "Try again" is about the windows the notice names. What is zoomed stays zoomed.
        if retry { self?.runtime.retryOwedWindows() }
      }
      return
    }
    let snapshot = state().snapshot
    let name = app?.name ?? Strings.productName
    let current = app.flatMap { snapshot.zoom(ofPID: $0.pid)?.appliedPercent } ?? ZoomSteps.base
    var percent: Int? = current
    let line: String
    switch failure.code {
    case .appWillNotShrink:
      if current <= ZoomSteps.base {
        // Not zoomed at all: "at its largest zoom" would be true and useless.
        line = Strings.HUD.windowTooLarge(name)
      } else {
        line = current >= ZoomSteps.maximum ? Strings.HUD.atLargestStep(name) : Strings.HUD.atLargest(name)
      }
      // The picture nudges, as a still would have.
      if let app { presenter.nudge(pid: app.pid) }
    case .windowInFullScreen:
      line = Strings.HUD.fullScreen(name)
    case .appDidNotAnswer:
      line = Strings.HUD.notResponding(name)
      percent = nil
    case .sizeStillOwed:
      line = Strings.HUD.sizeStillOwed(name)
      percent = nil
    case .tooManyLevels:
      line = Strings.HUD.tooManyLevels(max(1, snapshot.levels.count))
    case .virtualDisplayUnavailable:
      // A fix of its own means: not this macOS, but something in the way
      // that the user can end.
      line = failure.fix == MSCode.virtualDisplayUnavailable.defaultFix ? Strings.HUD.notAvailable : Strings.HUD.blocked
      percent = nil
    case .captureFailed:
      line = Strings.HUD.captureEnded
      percent = nil
    case .displaysChanging:
      line = Strings.HUD.displaysChanging
    case .accessibilityNotGranted, .screenRecordingNotGranted:
      line = Strings.HUD.needsPermissions
      percent = nil
    case .grantRefusedForThisBuild:
      // Granted, and the event tap is off all the same. The menu bar item
      // shows that state with a button that restarts the tool: the line
      // sends the user there, and the item is brought up to date for it.
      line = Strings.HUD.keysNotFollowed
      percent = nil
      refreshStatusItem()
    case .partialRestore:
      // Without a report there is nothing to name: the journal could not be
      // read. There is nothing to try again from either, so the notice says
      // what happened and what is left to do by hand.
      let outOfReach = failure.fix == Strings.Failures.recordOutOfReachFix
      let content = NoticeContent(
        text: Strings.Notices.recordUnreadable,
        detail: outOfReach ? Strings.Notices.recordOutOfReachDetail : Strings.Notices.recordUnreadableDetail, action: nil, isSticky: true)
      NoticePresenter.shared.show(content)
      return
    case .unexpected:
      // "Your windows are back" is not known beside a record that was out of
      // reach at the start, and the next start is the way out.
      line = failure.fix == Strings.Failures.recordOutOfReachFix ? Strings.HUD.recordOutOfReach : Strings.HUD.unexpected
      percent = nil
    case .usage, .noSuchApp, .notAZoomStep, .agentNotRunning, .agentUnreachableAfterUpgrade, .buildToolTooOld:
      // Mistakes of a command line: the terminal has said it.
      return
    }
    hud.show(
      HUDModel(appName: name, icon: app.flatMap { Self.icon(of: $0.pid) }, percent: percent, kind: .line(line)),
      over: app.flatMap { Self.frontWindowFrame(of: $0.pid, snapshot) })
  }

  /// Shows what the engine did on its own. Main thread.
  private func show(_ notices: [EngineNotice]) {
    let (snapshot, settings) = state()
    for notice in notices {
      switch notice {
      case .restored(let report, let reason):
        // Every window is back: a notice that still offers "Try again" for
        // some of them goes.
        if report.isComplete { NoticePresenter.shared.retireActionNotice() }
        // Words are for windows that are still away, and for a crash. A
        // complete restore that the user asked for, or that a display change
        // caused, speaks for itself. A lost capture is told by its failure.
        guard report.total > 0, reason != .captureFailed, !report.isComplete || reason == .afterCrash else { continue }
        NoticePresenter.shared.showRestoreNotice(report, afterCrash: reason == .afterCrash) { [weak self] retry in
          if retry { self?.runtime.retryOwedWindows() }
        }
      case .failure(let failure):
        showFailure(failure, for: lastExternalApp)
      case .fullScreenTurnedZoomOff(let app):
        hud.show(
          HUDModel(
            appName: app.name, icon: Self.icon(of: app.pid), percent: ZoomSteps.base, kind: .line(Strings.HUD.fullScreenTurnedOff(app.name))),
          over: Self.frontWindowFrame(of: app.pid, snapshot))
      case .rezoomed(let outcome):
        // The same pill as after a key press, so the same switch turns it off.
        guard settings.showHUD else { continue }
        hud.show(
          HUDModel(
            appName: outcome.app.name, icon: Self.icon(of: outcome.app.pid), percent: outcome.appliedPercent,
            kind: outcome.isFittedMaximum ? .fittedMaximum : .steps),
          over: Self.frontWindowFrame(of: outcome.app.pid, snapshot))
      }
    }
  }

  // MARK: From the event tap

  /// Runs a key the tool took. Called on the tap's thread; it only hands over.
  private func run(_ command: ShortcutCommand, plainKey: Bool) {
    switch command {
    case .zoomIn:
      runtime.submit(.frontmost, .zoomIn, plainKey: plainKey)
    case .zoomOut:
      runtime.submit(.frontmost, .zoomOut)
    case .reset:
      runtime.submit(.frontmost, .reset)
    case .restoreAll:
      runtime.restoreAll(retry: true)
    }
  }

  /// Reads the frontmost app's menus again when its reading is older than a
  /// minute. Main thread.
  ///
  /// An app that stays in front is never activated again, and its menus can
  /// change with its mode: without this its first reading would decide about
  /// the keys for as long as it stays in front. The key that asked is judged
  /// by the reading that exists (a reading takes up to half a second, far too
  /// long for a key); the new one is there for the next press.
  private func renewMenuReading() {
    guard let app = NSWorkspace.shared.frontmostApplication, app.processIdentifier != getpid() else { return }
    // Does nothing while the reading is fresh or another one is under way.
    menus.scan(pid: app.processIdentifier)
  }

  /// The hint in an app that keeps Command-plus for itself, once per app.
  private func showSelfZoomHint() {
    let (snapshot, settings) = state()
    guard settings.showSelfZoomHint, let app = lastExternalApp, settings.apps[app.bundleID]?.selfZoomHintShown != true else { return }
    edit { $0.update(app.bundleID, name: app.name) { $0.selfZoomHintShown = true } }
    hud.show(
      HUDModel(
        appName: app.name, icon: Self.icon(of: app.pid), percent: snapshot.zoom(ofPID: app.pid)?.appliedPercent ?? ZoomSteps.base,
        kind: .line(Strings.HUD.selfZoomHint(app.name))),
      over: Self.frontWindowFrame(of: app.pid, snapshot))
  }

  /// Moves the drawn cursor. Called on the tap's thread for every movement,
  /// so only the newest position reaches the main thread.
  private func cursorChanged(_ cursor: BridgeOutput.Cursor) {
    lock.lock()
    pendingCursor = cursor
    let scheduled = cursorScheduled
    cursorScheduled = true
    lock.unlock()
    guard !scheduled else { return }
    DispatchQueue.main.async { [self] in
      lock.lock()
      let newest = pendingCursor
      pendingCursor = nil
      cursorScheduled = false
      lock.unlock()
      if let newest { self.cursor.apply(newest) }
    }
  }

  // MARK: What the event tap reads

  /// Prepares the frontmost app's shortcut state. Main thread.
  private func refreshShortcuts() {
    let (snapshot, settings) = state()
    let identity = NSWorkspace.shared.frontmostApplication.flatMap(WorkspaceApps.identity)
    var hasApp = identity != nil
    var owner = KeyOwner.automatic
    var reading = MenuReading.unknown
    if let identity {
      if identity.pid == getpid() {
        // The tool's own windows: only the demo window is there to be zoomed,
        // and only while it is the window the keys go to. With Settings in
        // front of it the keys are Settings'.
        hasApp = setup?.isDemoKey == true
        owner = .tool
      } else {
        owner = settings.apps[identity.bundleID]?.keyOwner ?? .automatic
        reading = menus.reading(for: identity.pid)
        if let onlyApp, onlyApp != identity.bundleID { hasApp = false }
      }
    }
    board.shortcuts = ShortcutContext(
      hasFrontmostApp: hasApp, menus: reading, owner: owner,
      frontmostIsZoomed: identity.map { snapshot.zoom(ofPID: $0.pid) != nil } ?? false,
      anythingZoomed: !snapshot.apps.isEmpty || snapshot.hasUnresolvedWindows)
  }

  /// Asks for the levels to be prepared again, once, however often it is called.
  private func refreshWorldSoon() {
    lock.lock()
    let pending = worldRefreshPending
    worldRefreshPending = true
    lock.unlock()
    guard !pending else { return }
    worldQueue.async { [self] in
      lock.lock()
      worldRefreshPending = false
      lock.unlock()
      refreshWorld()
    }
  }

  /// Lists the windows on each level's display and hands the result to the
  /// pointer bridge. Runs on `worldQueue`.
  private func refreshWorld() {
    let (snapshot, settings) = state()
    let overlays = presenter.overlays()
    var levels: [BridgeLevel] = []
    var numbers: [LevelKey: Int] = [:]
    var leftOut: [LevelKey: Set<Int>] = [:]
    if !overlays.isEmpty {
      let windows = WindowServer.onScreenWindows()
      var order: [Int: Int] = [:]
      for (index, window) in windows.enumerated() { order[Int(window.id)] = index }
      // Front to back, in the stacking order of the overlays.
      for overlay in overlays.sorted(by: { (order[$0.window] ?? .max) < (order[$1.window] ?? .max) }) {
        let level = snapshot.level(for: overlay.level.key) ?? overlay.level
        // Which of the windows the picture leaves out is the capture's to
        // say: the list it has in force, not the rule applied once more to
        // the windows of this moment, which the capture may not have yet.
        let listed = windows.filter { PictureRule.isOn(level, frame: $0.frame) }
          .map { BridgeLevel.Listed(number: Int($0.id), frame: $0.frame, owner: $0.owner) }
        let made = BridgeLevel.make(key: level.key, geometry: level.geometry, windows: listed, leftOut: overlay.leftOut, zoomed: level.pids)
        levels.append(made.level)
        numbers[level.key] = overlay.window
        leftOut[level.key] = made.hidden
      }
    }
    // Every display of the tool's own is fenced, also the ones whose level is
    // gone: they stay for two minutes, and a pointer that gets onto one is
    // sent back to the middle of the main display.
    let fences = DisplayAdapter.virtualDisplayBounds()
    let main = CGDisplayBounds(CGMainDisplayID())
    board.update(
      world: BridgeWorld(
        levels: levels, covered: snapshot.covered, speedCompensation: settings.pointerSpeedCompensation, fences: fences,
        home: CGPoint(x: main.midX, y: main.midY)),
      overlays: numbers, leftOut: leftOut)

    // Menus, popovers and sheets come and go: while a level exists the list
    // is kept fresh. And while one of the tool's displays exists, so is the fence.
    if overlays.isEmpty, fences.isEmpty {
      worldTimer?.cancel()
      worldTimer = nil
    } else if worldTimer == nil {
      let timer = DispatchSource.makeTimerSource(queue: worldQueue)
      timer.schedule(deadline: .now() + Self.worldInterval, repeating: Self.worldInterval)
      timer.setEventHandler { [weak self] in self?.refreshWorld() }
      timer.resume()
      worldTimer = timer
    }
  }

  // MARK: Apps

  private func appActivated(_ app: NSRunningApplication) {
    if app.processIdentifier != getpid(), let identity = WorkspaceApps.identity(app) {
      lastExternalApp = identity
      // Its menus are read now, in the background, never at a key press.
      menus.scan(pid: identity.pid)
      checkFullScreen(of: identity.pid)
    }
    presenter.appActivated(pid: app.processIdentifier)
    refreshShortcuts()
    statusItem?.refresh()
  }

  private static func icon(of pid: Int32) -> NSImage? {
    NSRunningApplication(processIdentifier: pid)?.icon
  }

  /// Where an app's front window is on screen: through its level's picture
  /// when it is zoomed.
  private static func frontWindowFrame(of pid: Int32, _ snapshot: ZoomSnapshot) -> CGRect? {
    // Of the tool's own windows only one with a title bar can be meant: the
    // picture is a window of the tool too, and as large as the screen.
    guard
      let window = WindowServer.onScreenWindows().first(where: {
        $0.owner == pid && $0.layer == 0 && !AccessibilityWindows.isOwnHelper($0.id, pid: pid)
      })
    else { return nil }
    let center = CGPoint(x: window.frame.midX, y: window.frame.midY)
    if let level = snapshot.levels.first(where: { $0.geometry.virtualBounds.contains(center) }) {
      return level.geometry.toReal(window.frame)
    }
    return window.frame
  }

  // MARK: Menu bar item

  private func refreshStatusItem() {
    let snapshot = state().snapshot
    let state: StatusItemController.State
    if !AXIsProcessTrusted() {
      state = .attention(Strings.Popover.accessibilityOff)
    } else if !CGPreflightScreenCaptureAccess() {
      state = .attention(Strings.Popover.screenRecordingOff)
    } else if !tap.isRunning {
      // Both are granted, and the keys still do not reach the tool.
      state = .attention(Strings.Popover.keysNotFollowed)
    } else if snapshot.hasUnresolvedWindows {
      state = .attention(Strings.Popover.restoreAllWindows)
    } else {
      state = snapshot.apps.isEmpty ? .idle : .zoomed(snapshot.apps.count)
    }
    statusItem?.update(state)
    statusItem?.refresh()
  }

  /// Whether plain Command-plus is the tool's in an app right now.
  private func toolTakesKeys(in app: AppIdentity, _ settings: Settings) -> Bool {
    switch settings.apps[app.bundleID]?.keyOwner ?? .automatic {
    case .tool: return true
    case .app: return false
    case .automatic: return menus.reading(for: app.pid).zoomKeys == .free
    }
  }

  /// Looks, off the main thread, whether an app's front window is in native
  /// full screen, where zoom is not available, and refreshes an open popover
  /// when the answer changed.
  private func checkFullScreen(of pid: Int32) {
    // Not on the world queue: an app that does not answer takes a second per
    // request, and the pointer bridge's list of windows must not wait for it.
    DispatchQueue.global(qos: .userInitiated).async { [self] in
      let app = AXUIElementCreateApplication(pid)
      AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)
      var window: CFTypeRef?
      var value: CFTypeRef?
      var isFullScreen = false
      if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &window) == .success, let window,
        CFGetTypeID(window) == AXUIElementGetTypeID(),
        AXUIElementCopyAttributeValue(window as! AXUIElement, "AXFullScreen" as CFString, &value) == .success
      {
        isFullScreen = value as? Bool ?? false
      }
      lock.lock()
      let changed = fullScreenApps.contains(pid) != isFullScreen
      if isFullScreen { fullScreenApps.insert(pid) } else { fullScreenApps.remove(pid) }
      lock.unlock()
      if changed { DispatchQueue.main.async { [self] in statusItem?.refresh() } }
    }
  }

  private func popoverModel() -> PopoverModel {
    let (snapshot, settings) = state()
    // In the order in which each stands in the way of the next: without
    // Accessibility there is no event tap, and with a tap that is off every
    // zoom is refused, whatever else is the matter.
    let problem: PopoverProblem?
    if !AXIsProcessTrusted() {
      problem = .accessibilityOff
    } else if !CGPreflightScreenCaptureAccess() {
      problem = .screenRecordingOff
    } else if !tap.isRunning {
      problem = .keysNotFollowed
    } else {
      problem = snapshot.hasUnresolvedWindows ? .windowsAway : nil
    }
    // While a permission is missing no zoom can start, so no stepper offers one.
    let paused = problem?.pausesZoom == true
    var frontmost: FrontmostRow?
    var startKey = Strings.Keys.zoomIn
    if let app = lastExternalApp, NSRunningApplication(processIdentifier: app.pid)?.isTerminated == false {
      // The answer may have changed since the app came to the front.
      checkFullScreen(of: app.pid)
      lock.lock()
      let fullScreen = fullScreenApps.contains(app.pid)
      lock.unlock()
      let zoom = snapshot.zoom(ofPID: app.pid)
      let percent = zoom?.appliedPercent ?? ZoomSteps.base
      let takes = toolTakesKeys(in: app, settings)
      let owner = settings.apps[app.bundleID]?.keyOwner ?? .automatic
      // "Reading the menus" is said only while they are being read.
      let reading = owner == .automatic && menus.reading(for: app.pid).zoomKeys == .unknown && menus.isScanning(pid: app.pid)
      // At a fitted maximum (148% of 150%) the button stays: what the app
      // allows can have changed since (a sidebar that was closed), and the
      // engine tries the step again. A larger window alone changes nothing.
      let atLargest = percent >= ZoomSteps.maximum
      if !takes { startKey = Strings.Keys.alwaysZoomIn }
      let detail: String
      if paused {
        // No key zooms now. The line that leads the popover says why.
        detail = ""
      } else if fullScreen {
        detail = Strings.Popover.appInFullScreen(app.name)
      } else if takes {
        detail = Strings.Popover.toolTakesKey(app.name)
      } else {
        detail = reading ? Strings.Popover.menusNotReadYet(app.name) : Strings.Popover.appKeepsKey(app.name)
      }
      frontmost = FrontmostRow(
        target: AppRef(id: app.bundleID, pid: app.pid), name: app.name, icon: Self.icon(of: app.pid), percent: percent, detail: detail,
        // In full screen, and while zoom is paused, the keys do nothing, so there is no owner to switch.
        ownerActionTitle: fullScreen || paused ? nil : (takes ? Strings.Popover.giveKeyBack : Strings.Popover.takeKeyHere),
        canZoomIn: !atLargest && !fullScreen && !paused, canZoomOut: percent > ZoomSteps.base && !paused,
        zoomInHelp: fullScreen ? Strings.HUD.fullScreen(app.name) : (atLargest ? Strings.Popover.largestTooltip(app.name) : nil),
        canReset: zoom != nil,
        ownerActionLabel: takes ? Strings.Popover.giveKeyBackLabel(app.name) : Strings.Popover.takeKeyLabel(app.name))
    }
    // The app in front has its row above; the list holds the others.
    let rows = snapshot.apps.filter { $0.app.pid != frontmost?.target.pid }.map { zoom -> ZoomedAppRow in
      let atLargest = zoom.appliedPercent >= ZoomSteps.maximum
      return ZoomedAppRow(
        target: AppRef(id: zoom.app.bundleID, pid: zoom.app.pid), name: zoom.app.name, icon: Self.icon(of: zoom.app.pid),
        percent: zoom.appliedPercent, canZoomIn: !atLargest && !paused, canZoomOut: !paused,
        zoomInHelp: atLargest ? Strings.Popover.largestTooltip(zoom.app.name) : nil)
    }
    // The key works while macOS delivers keys to the tap, which can end
    // after the tap was started: when Accessibility is taken away again.
    return PopoverModel(
      problem: problem, frontmost: frontmost, zoomedApps: rows, startKey: startKey, restoreKeyWorks: tap.isEnabled)
  }

  private func popoverActions() -> PopoverActions {
    var actions = PopoverActions()
    actions.zoomIn = { [weak self] app in self?.runtime.submit(.pid(app.pid), .zoomIn) }
    actions.zoomOut = { [weak self] app in self?.runtime.submit(.pid(app.pid), .zoomOut) }
    actions.reset = { [weak self] app in self?.runtime.submit(.pid(app.pid), .reset) }
    actions.toggleKeyOwner = { [weak self] target in
      guard let self, let app = lastExternalApp, app.pid == target.pid else { return }
      let takes = toolTakesKeys(in: app, state().settings)
      edit { $0.update(app.bundleID, name: app.name) { $0.keyOwner = takes ? .app : .tool } }
    }
    actions.restoreAll = { [weak self] in
      self?.statusItem?.close()
      self?.runtime.restoreAll(retry: true)
    }
    actions.openSettings = { [weak self] in
      self?.statusItem?.close()
      self?.showSettings()
    }
    actions.quit = { [weak self] in self?.runtime.quit() }
    actions.fix = { [weak self] problem in
      self?.statusItem?.close()
      switch problem {
      case .accessibilityOff: self?.showSetup(opening: .accessibility)
      case .screenRecordingOff: self?.showSetup(opening: .screenRecording)
      // The first step of MS1003's fix: the windows go back, the tool ends
      // and is started again, with a new event tap.
      case .keysNotFollowed: self?.relaunch()
      case .windowsAway: self?.runtime.restoreAll(retry: true)
      }
    }
    return actions
  }

  // MARK: Windows

  /// Opens the setup window.
  ///
  /// - Parameter permission: A permission whose pane in System Settings is
  ///   opened at once: "Fix…" in the popover is one click, not two.
  private func showSetup(opening permission: Permission? = nil) {
    if setup == nil {
      let controller = SetupWindowController()
      controller.onDone = { [weak self] finished in
        guard let self else { return finished(true) }
        // The window is on its way back: from now on no key zooms it.
        refreshShortcuts()
        // The demo window goes back to 100% first, and only then closes: a
        // window that closes on its way back cannot be put back, and the
        // tool would stay zoomed. After that the setup is not shown again.
        resetDemoWindow(attemptsLeft: 2) { [weak self] back in
          finished(back)
          guard back else {
            self?.refreshShortcuts()
            return
          }
          self?.edit { $0.setupCompleted = true }
          self?.setup = nil
          self?.refreshShortcuts()
        }
      }
      controller.onRestart = { [weak self] in self?.relaunch() }
      controller.onGranted = { [weak self] in
        self?.startTapIfNeeded()
        self?.refreshStatusItem()
        // The window is the demo now: the keys must know before the first press.
        self?.refreshShortcuts()
      }
      setup = controller
    }
    setup?.show()
    if let permission { setup?.openSystemSettings(for: permission) }
    refreshShortcuts()
  }

  private func showSettings() {
    if settingsWindow == nil {
      let controller = SettingsWindowController()
      controller.state = { [weak self] in
        let state = self?.state()
        return (state?.settings ?? Settings(), state?.snapshot ?? ZoomSnapshot())
      }
      controller.edit = { [weak self] change in self?.edit(change) }
      controller.onShowDemo = { [weak self] in self?.showSetup() }
      // An app that is removed from the list goes back to 100% first. A
      // window that could not be put back is told by the reply, as after
      // any reset; here only "is it back" matters.
      controller.onRemove = { [weak self] bundleID, done in
        guard let self else { return }
        // Every running copy of the app, found by its exact id. A name is
        // not guessed here: the row stands for one id, and an app that is
        // only called like it has a row of its own.
        let copies = runtime.apps.runningApps().filter { $0.bundleID == bundleID }
        // Not running: nothing to put back, and nothing in the way.
        guard !copies.isEmpty else {
          done(true)
          return
        }
        // The entry goes only when every copy is back at 100%: it is the
        // entry of all of them.
        let pending = DispatchGroup()
        var back = true
        for copy in copies {
          pending.enter()
          runtime.submit(.pid(copy.pid), .reset) { result in
            DispatchQueue.main.async {
              switch result {
              // A key press that arrived during the reset is folded into
              // it, and the answer is then the zoom's: above 100% the copy
              // is not back.
              case .success(let outcome): if outcome.appliedPercent > ZoomSteps.base { back = false }
              // A copy that quit in the meantime has nothing to put back.
              case .failure(let failure): if failure.code != .noSuchApp { back = false }
              }
              pending.leave()
            }
          }
        }
        pending.notify(queue: .main) { done(back) }
      }
      controller.doctorReport = { [weak self] done in
        // The report asks the engine, which may be waiting for the main
        // thread, and can take seconds: it gets a thread of its own.
        DispatchQueue.global(qos: .userInitiated).async {
          guard let self else { return }
          let report = Doctor.report(agent: self.runtime)
          let text = CLIRenderer.json(ControlReply(exitCode: report.isHealthy ? 0 : MSCode.accessibilityNotGranted.exitCode, doctor: report))
          DispatchQueue.main.async { done(text) }
        }
      }
      settingsWindow = controller
    }
    settingsWindow?.show()
  }

  /// Puts the demo window back at 100% and says, on the main thread, whether
  /// it is back.
  ///
  /// A key press that arrives during the reset is folded into it, and the
  /// folded step can zoom the window once more. So the result is looked at,
  /// and the reset is asked for again, at most `attemptsLeft` more times.
  private func resetDemoWindow(attemptsLeft: Int, _ done: @escaping (Bool) -> Void) {
    runtime.submit(.pid(getpid()), .reset) { [weak self] result in
      DispatchQueue.main.async {
        var back = false
        if case .success(let outcome) = result { back = outcome.appliedPercent == ZoomSteps.base }
        // A run whose journal stayed unread cannot have zoomed this window:
        // the window did not exist before that run started, and every zoom
        // is refused. This refusal therefore proves that there is nothing to
        // put back, and must not keep Setup open forever.
        if case .failure(let failure) = result,
          failure.code == .partialRestore,
          failure.what == Strings.Failures.recordOutOfReach
        {
          back = true
        }
        if back || attemptsLeft == 0 { return done(back) }
        guard let self else { return done(false) }
        self.resetDemoWindow(attemptsLeft: attemptsLeft - 1, done)
      }
    }
  }

  /// Starts the tool again once this process has ended, so that a permission
  /// granted meanwhile takes effect, or so that the tool gets a new event
  /// tap. Windows are restored first.
  private func relaunch() {
    // Launch Services gives the app a clean environment, so a state folder
    // of this agent's own is named to `open` itself: the new agent must read
    // the settings and the record this one leaves. A development build is
    // started by the shell, which hands its environment on.
    let again =
      AppLocation.bundlePath.map { bundle in
        (["/usr/bin/open", "-n"] + AppLocation.stateFolderForOpen + ["-a", bundle]).map(Self.quoted).joined(separator: " ")
      } ?? "\(Self.quoted(AppLocation.executableURL.path)) agent --foreground"
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    // The new process can take the lock only after this one is gone.
    process.arguments = ["-c", "while kill -0 \(getpid()) 2>/dev/null; do sleep 0.1; done; \(again) >/dev/null 2>&1 &"]
    do {
      try process.run()
    } catch {
      // Without the helper nothing would start the tool again: it stays,
      // and the user is told to restart it by hand.
      Log.error("the restart helper could not be started: \(error.localizedDescription)")
      NoticePresenter.shared.show(NoticeContent(text: Strings.Notices.restartByHand, detail: nil, action: nil, isSticky: true))
      return
    }
    runtime.quit()
  }

  private static func quoted(_ path: String) -> String {
    "'" + path.replacingOccurrences(of: "'", with: "'\\''") + "'"
  }
}
