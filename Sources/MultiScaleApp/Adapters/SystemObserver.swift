import AppKit
import ApplicationServices
import CoreGraphics
import MultiScaleCore

/// Watches the system and tells the engine what happened: apps that come and
/// go, windows that open, desktops, displays, sleep and the session.
///
/// It only translates. What to do about an event is the engine's decision.
final class SystemObserver {
  private let runtime: AgentRuntime
  private var tick: Timer?
  /// Accessibility observers of the zoomed apps, by process.
  private var windowObservers: [Int32: AXObserver] = [:]
  /// The real displays as last seen, to tell a real change from the tool's own.
  private var displaySignature = ""
  /// Waits for the session to be back for a while.
  private var settle: DispatchWorkItem?
  /// Waits to see whether a change of the real displays lasts.
  private var confirmation: DispatchWorkItem?
  /// Waits for the real displays to be quiet for a while.
  private var displaySettlement: DispatchWorkItem?
  /// Whether the engine was told that the displays are changing and has not
  /// yet been told that they settled. The engine keeps the two reasons to
  /// pause apart, so each "changing" needs its own "settled".
  private var settlementOwed = false
  private var paused = false
  /// Why the session is away: sleep, a locked screen, another user's session.
  private var pauses = SessionPauses()
  /// Asks the screen whether it is still locked, while an unlock is waited for.
  private var unlockCheck: Timer?
  /// When an app's windows may be asked for an observer again, after the
  /// app did not answer.
  private var observeAgainAfter: [Int32: Date] = [:]
  /// The window notifications an app's observer is still without, by process,
  /// as the pure decision of ``RegistrationPlan``: what the app did not answer
  /// is asked again at the states the engine reports, never sooner than the
  /// pause after the last try — an answer that never comes (the app will
  /// never send it) is not asked again.
  private var registrationPlans: [Int32: RegistrationPlan] = [:]
  /// One scheduled pass of asking again for unanswered notifications, waiting
  /// on the engine queue. A quiet zoom reports no new state for ``update(_:)``
  /// to follow, so the asking keeps its own cadence: without it a registration
  /// the app never answered would stay unasked for as long as the zoom lasts.
  private var registrationRetry: DispatchWorkItem?
  /// Moves and resizes of zoomed apps' windows that are on their way to the
  /// engine, by process: which look is waiting or running, and the timer of
  /// one that waits. Main thread only.
  private var frameLooks = PendingLooks<Int32>()
  private var frameTimers: [Int32: DispatchWorkItem] = [:]

  /// How long the displays must be quiet before zoom is applied again (decision R11).
  static let settleTime: TimeInterval = 0.5
  /// How long a change of the real displays must last before it counts.
  static let confirmationTime: TimeInterval = 0.3
  /// How often a locked screen is asked whether it is open again.
  static let unlockCheckInterval: TimeInterval = 5
  /// How long an app that did not answer is left alone before its windows
  /// are asked for an observer again.
  static let observeRetryPause: TimeInterval = 10
  /// How long moves and resizes of a zoomed app's windows are gathered
  /// before the engine looks. A drag sends dozens a second; the engine asks
  /// the app about every window each time.
  static let frameChangePause: TimeInterval = 0.25

  init(runtime: AgentRuntime) {
    self.runtime = runtime
  }

  /// Starts watching. Called once, on the main thread.
  func start() {
    let workspace = NSWorkspace.shared.notificationCenter
    workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
      self?.runtime.send(.appActivated(pid: app.processIdentifier))
    }
    workspace.addObserver(forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
        let identity = WorkspaceApps.identity(app)
      else { return }
      self?.runtime.send(.appLaunched(identity))
    }
    workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification, object: nil, queue: .main) { [weak self] note in
      guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication else { return }
      self?.runtime.send(.appTerminated(pid: app.processIdentifier))
    }
    workspace.addObserver(forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
      self?.runtime.send(.desktopChanged)
    }

    // Sleep, another user's session, logout: windows go back first (decision R12).
    let begins: [(Notification.Name, SessionPauses.Reason)] = [
      (NSWorkspace.willSleepNotification, .sleep), (NSWorkspace.sessionDidResignActiveNotification, .otherSession),
      (NSWorkspace.willPowerOffNotification, .poweringOff),
    ]
    for (name, reason) in begins {
      workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.pause(reason) }
    }
    let ends: [(Notification.Name, SessionPauses.Reason)] = [
      (NSWorkspace.didWakeNotification, .sleep), (NSWorkspace.sessionDidBecomeActiveNotification, .otherSession),
    ]
    for (name, reason) in ends {
      workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in self?.resume(reason) }
    }
    let distributed = DistributedNotificationCenter.default()
    distributed.addObserver(forName: Notification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
      self?.pause(.lockedScreen)
    }
    distributed.addObserver(forName: Notification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
      self?.resume(.lockedScreen)
    }

    // Displays: any reconfiguration is looked at, but only a change of the
    // real displays counts. The tool's own virtual displays come and go all the time.
    displaySignature = Self.signatureOfRealDisplays()
    NotificationCenter.default.addObserver(
      forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
    ) { [weak self] _ in self?.displaysMayHaveChanged() }
  }

  /// Follows the zoom state: the periodic check runs only while the engine
  /// needs it (something is zoomed, a window waits to be restored, a launched
  /// app's windows are awaited), and each zoomed app's windows are observed.
  ///
  /// - Parameter snapshot: The new state. Called on the engine queue.
  func update(_ snapshot: ZoomSnapshot) {
    let pids = snapshot.pidsNeedingWindowObservation
    let needsTick = snapshot.needsPeriodicCheck
    // Creating an observer talks to the app, so it happens here, off the main
    // thread. Only for the tool's own windows it moves to the main thread.
    let known = Set(windowObservers.keys)
    for pid in pids.subtracting(known) { observeWindows(of: pid) }
    // An observer that heard only part of what was registered asks for the
    // rest again: while the app stays zoomed nothing else ever would, and a
    // move or resize the tool never hears of leaves the record up to two
    // seconds behind for as long as the zoom lasts.
    for pid in pids.intersection(known) { reregisterUnanswered(of: pid) }
    for pid in known.subtracting(pids) { stopObservingWindows(of: pid) }
    scheduleRegistrationRetry()
    DispatchQueue.main.async { [weak self] in self?.setTick(needsTick) }
  }

  /// Keeps the asking-again for unanswered notifications running on its own
  /// cadence, for as long as any are missing. Called on the engine queue.
  ///
  /// The pass runs at the earliest moment a plan's pause has passed, as the
  /// pure decision of ``RegistrationPlan.retryPass(in:at:)`` says, and every
  /// pass schedules the next: a registration that stays unanswered is asked
  /// once a pause for as long as the zoom lasts, never more often.
  private func scheduleRegistrationRetry() {
    registrationRetry?.cancel()
    registrationRetry = nil
    let now = Date().timeIntervalSince1970
    guard let wait = RegistrationPlan.retryPass(in: Array(registrationPlans.values), at: now) else { return }
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.registrationRetry = nil
      for pid in Array(self.registrationPlans.keys) { self.reregisterUnanswered(of: pid) }
      self.scheduleRegistrationRetry()
    }
    registrationRetry = work
    runtime.engineQueue.asyncAfter(deadline: .now() + wait, execute: work)
  }

  // MARK: Displays and session

  /// Whether the screen is locked, as the session itself says; `nil` when
  /// it says nothing at all. A session that names no lock is not locked.
  private static func screenIsLocked() -> Bool? {
    guard let session = CGSessionCopyCurrentDictionary() as? [String: Any] else { return nil }
    return session["CGSSessionScreenIsLocked"] as? Bool ?? false
  }

  /// One of the reasons for a pause ended. Zoom comes back only when none
  /// is left: a Mac that wakes with its screen still locked is not back
  /// with its user (see ``SessionPauses``).
  private func resume(_ reason: SessionPauses.Reason) {
    // The word of a lock or an unlock travels between processes: it can
    // come after the wake it belongs to, or be lost. The session itself says
    // whether the screen is locked, at every end of a reason.
    let back = pauses.ended(reason, screenIsLocked: Self.screenIsLocked())
    followUnlock()
    // The screen turned out to be locked, and no pause was ever announced
    // (the word of the sleep or of the lock was missed): the engine is told
    // now, or zoom would stay on behind the locked screen.
    if pauses.isPaused, !paused { enterPause() }
    guard back else { return }
    resumeAfterSettling()
  }

  /// Asks the screen every few seconds whether it is open again, for as
  /// long as a locked screen is what keeps the session away.
  ///
  /// The word of an unlock travels between processes and can be lost. When
  /// the lock is the last reason, no other reason ends afterwards, nobody
  /// would ask the screen again, and zoom would stay off until the next
  /// sleep. Called after every change of the reasons. Main thread.
  private func followUnlock() {
    guard pauses.waitsForUnlock else {
      unlockCheck?.invalidate()
      unlockCheck = nil
      return
    }
    guard unlockCheck == nil else { return }
    let timer = Timer(timeInterval: Self.unlockCheckInterval, repeats: true) { [weak self] _ in
      // Still locked, or no answer: the next look comes in a few seconds.
      guard let self, Self.screenIsLocked() == false else { return }
      self.resume(.lockedScreen)
    }
    RunLoop.main.add(timer, forMode: .common)
    unlockCheck = timer
  }

  private func pause(_ reason: SessionPauses.Reason) {
    pauses.began(reason)
    followUnlock()
    enterPause()
  }

  /// Tells the engine that the session is away. Called with every reason
  /// that begins, and when the screen is found locked without one.
  private func enterPause() {
    settle?.cancel()
    // What the displays do while the session is away is looked at when it
    // is back: the settlement that is owed is sent then.
    displaySettlement?.cancel()
    paused = true
    runtime.send(.sessionWillPause)
  }

  private func resumeAfterSettling() {
    guard paused else { return }
    settle?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      // Locked in the meantime, and the word of it has not come: the
      // session is not back, and the lock is waited for like any other.
      if Self.screenIsLocked() == true {
        self.pauses.began(.lockedScreen)
        self.followUnlock()
        return
      }
      self.paused = false
      self.displaySignature = Self.signatureOfRealDisplays()
      // The displays are taken as they are now.
      if self.settlementOwed {
        self.settlementOwed = false
        self.runtime.send(.displaysSettled)
      }
      self.runtime.send(.sessionResumed)
    }
    settle = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleTime, execute: work)
  }

  private func displaysMayHaveChanged() {
    let signature = Self.signatureOfRealDisplays()
    // The tool's own display appeared, went away or was moved: the real ones are as before.
    guard signature != displaySignature else {
      runtime.engineQueue.async { [weak self, runtime] in
        // A slot in use that macOS moved for good: its level's geometry is
        // wrong now, so the engine starts over as after a real display change.
        guard runtime.displays.reassertPlaces() else { return }
        runtime.send(.displaysChanging)
        DispatchQueue.main.async {
          // A change of the real displays whose quiet time still runs says
          // "settled" itself when that time is over. Said here, it would
          // end the pause of that change early: the engine has one flag for
          // both.
          if let self, self.settlementOwed { return }
          runtime.send(.displaysSettled)
        }
      }
      return
    }
    // "Settled" means quiet. A change that may be a new one stops the wait
    // for the settlement of the one before; ``confirmDisplayChange()``
    // starts it again, whether this change lasts or not.
    displaySettlement?.cancel()
    // While the tool's own displays come and go, macOS rearranges the Dock
    // and the menu bar, and a real display's usable area can differ for a
    // moment. Only a change that is still there a little later counts.
    confirmation?.cancel()
    let work = DispatchWorkItem { [weak self] in self?.confirmDisplayChange() }
    confirmation = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.confirmationTime, execute: work)
  }

  /// Acts on a change of the real displays that lasted.
  private func confirmDisplayChange() {
    let signature = Self.signatureOfRealDisplays()
    guard signature != displaySignature else {
      // It did not last. The settlement of an earlier change is still owed.
      if settlementOwed, !paused { settleDisplaysLater() }
      return
    }
    Log.info("the real displays changed from [\(displaySignature)] to [\(signature)]")
    displaySignature = signature
    guard !paused else { return }
    runtime.send(.displaysChanging)
    settlementOwed = true
    settleDisplaysLater()
  }

  /// Tells the engine that the displays settled, once there was no further
  /// real change for half a second.
  private func settleDisplaysLater() {
    displaySettlement?.cancel()
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      self.settlementOwed = false
      self.runtime.send(.displaysSettled)
    }
    displaySettlement = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.settleTime, execute: work)
  }

  /// A description of the real displays that changes whenever one of them is
  /// added, removed, moved, resized, or gets a different usable area.
  private static func signatureOfRealDisplays() -> String {
    NSScreen.screens.compactMap { screen -> String? in
      guard let id = DisplayAdapter.displayID(of: screen), DisplayAdapter.isReal(id) else { return nil }
      return "\(id):\(screen.frame):\(screen.visibleFrame)"
    }.sorted().joined(separator: "|")
  }

  // MARK: Periodic check

  private func setTick(_ needed: Bool) {
    if needed, tick == nil {
      // Every two seconds while a level exists (decision R9).
      tick = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.runtime.send(.tick) }
    } else if !needed {
      tick?.invalidate()
      tick = nil
    }
  }

  // MARK: Windows of zoomed apps

  private func observeWindows(of pid: Int32) {
    // An app that did not answer a moment ago is not asked at every change
    // of the state: each try can cost three seconds.
    if let after = observeAgainAfter[pid], Date() < after { return }
    // The tool's own windows are served inside this process, on the calling
    // thread, and AppKit must be called on the main one.
    let made = try? AccessibilityWindows.ownWindows(pid) { makeObserver(for: pid) }
    guard let observer = made ?? nil else {
      observeAgainAfter[pid] = Date().addingTimeInterval(Self.observeRetryPause)
      return
    }
    observeAgainAfter[pid] = nil
    windowObservers[pid] = observer
  }

  /// Asks an app's observer once more for the notifications it is still
  /// without. Engine queue, from ``update(_:)``.
  ///
  /// The observer itself is kept: the notifications it did take still arrive
  /// while the missing ones are re-asked. What is answered, or what the app
  /// will never send, leaves the list; only the rest is tried again after
  /// ``observeRetryPause``.
  private func reregisterUnanswered(of pid: Int32) {
    let now = Date().timeIntervalSince1970
    guard var plan = registrationPlans[pid], plan.mayRetry(at: now) else { return }
    guard let observer = windowObservers[pid] else {
      registrationPlans[pid] = nil
      return
    }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)
    let context = Unmanaged.passUnretained(self).toOpaque()
    for name in plan.missing {
      switch AXObserverAddNotification(observer, app, name as CFString, context) {
      case .success, .notificationAlreadyRegistered:
        plan.record(name, outcome: .taken, at: now)
      case .notificationUnsupported:
        plan.record(name, outcome: .unsupported, at: now)
      default:
        plan.record(name, outcome: .unanswered, at: now)
      }
    }
    registrationPlans[pid] = plan.missing.isEmpty ? nil : plan
  }

  /// Creates the observer of one app's windows and adds it to the main run loop.
  private func makeObserver(for pid: Int32) -> AXObserver? {
    var observer: AXObserver?
    let callback: AXObserverCallback = { _, element, notification, context in
      guard let context else { return }
      var pid: pid_t = 0
      AXUIElementGetPid(element, &pid)
      let observer = Unmanaged<SystemObserver>.fromOpaque(context).takeUnretainedValue()
      let name = notification as String
      if name == kAXWindowMovedNotification as String || name == kAXWindowResizedNotification as String {
        observer.windowFramesChanged(in: pid)
      } else {
        observer.runtime.send(.windowsChanged(pid: pid))
      }
    }
    guard AXObserverCreate(pid, callback, &observer) == .success, let observer else { return nil }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)
    let context = Unmanaged.passUnretained(self).toOpaque()
    var taken = 0
    var unanswered = 0
    // Moves and resizes too: where a zoomed window is has to be on record
    // when its app quits, and the periodic check alone is up to two seconds
    // behind (see ``windowFramesChanged(in:)``).
    let notifications = [
      kAXWindowCreatedNotification, kAXFocusedWindowChangedNotification, kAXMainWindowChangedNotification, kAXWindowMovedNotification,
      kAXWindowResizedNotification,
    ]
    var plan = RegistrationPlan(pause: Self.observeRetryPause)
    let now = Date().timeIntervalSince1970
    for notification in notifications {
      switch AXObserverAddNotification(observer, app, notification as CFString, context) {
      case .success, .notificationAlreadyRegistered:
        taken += 1
        plan.record(notification as String, outcome: .taken, at: now)
      // The app will never send it: asking again changes nothing.
      case .notificationUnsupported:
        plan.record(notification as String, outcome: .unsupported, at: now)
      default:
        unanswered += 1
        plan.record(notification as String, outcome: .unanswered, at: now)
      }
    }
    registrationPlans[pid] = plan.missing.isEmpty ? nil : plan
    // The app did not answer and nothing was taken: an observer that hears
    // nothing must not count as one. Nothing is kept, and the next change of
    // the state after a pause asks again.
    guard taken > 0 || unanswered == 0 else {
      registrationPlans[pid] = nil
      return nil
    }
    CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
    return observer
  }

  /// A window of a zoomed app was moved or resized. Main thread (the
  /// observers' run loop source is on it).
  ///
  /// The engine keeps a zoomed window's record in step with the window, so
  /// that the record an app leaves when it quits has the size the app saves
  /// (a record with an older size finds no window at the next launch, and
  /// the window is zoomed from its shrunken size). It looks at the windows
  /// at its periodic check, two seconds apart; this brings it there a
  /// quarter of a second after a change. The changes of a drag are gathered:
  /// one look is on its way at a time, also while the engine is still at it,
  /// and a change during that time gets one more look afterwards (see
  /// ``PendingLooks``). A drag that outruns the engine therefore never puts
  /// more than one look in front of a reset, a restore or a quit.
  private func windowFramesChanged(in pid: Int32) {
    guard frameLooks.changed(pid) else { return }
    lookAtFramesLater(of: pid)
  }

  /// Starts the wait for one look at an app's windows. Main thread.
  private func lookAtFramesLater(of pid: Int32) {
    let work = DispatchWorkItem { [weak self] in
      guard let self else { return }
      frameTimers[pid] = nil
      // The look's number comes back with its end: an end that belongs to a
      // look from before the app was forgotten says nothing about this one.
      let look = frameLooks.started(pid)
      runtime.send(.windowsChanged(pid: pid), quiet: true) { [weak self] in
        // The engine is done. A change that came meanwhile gets its look now.
        DispatchQueue.main.async {
          guard let self, self.frameLooks.finished(pid, look: look) else { return }
          self.lookAtFramesLater(of: pid)
        }
      }
    }
    frameTimers[pid] = work
    DispatchQueue.main.asyncAfter(deadline: .now() + Self.frameChangePause, execute: work)
  }

  private func stopObservingWindows(of pid: Int32) {
    // The look that is on its way belongs to the main thread, like the rest of them.
    DispatchQueue.main.async { [weak self] in
      self?.frameTimers.removeValue(forKey: pid)?.cancel()
      self?.frameLooks.forget(pid)
    }
    observeAgainAfter[pid] = nil
    registrationPlans[pid] = nil
    guard let observer = windowObservers.removeValue(forKey: pid) else { return }
    CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .defaultMode)
  }
}
