import AppKit
import CoreImage
import MultiScaleCore
import QuartzCore
import ScreenCaptureKit

/// The picture: a still over each window while it moves, and the live
/// capture of each level drawn over the real display.
///
/// The engine calls it on its own queue and may be kept waiting for a bounded
/// time. Windows and layers are touched on the main thread only; the engine's
/// queue asks the main thread, never the other way round (decision R1).
final class Presenter: PresentationPort {
  /// Called off the main thread when a level's capture ended by itself.
  var onCaptureEnded: ((LevelKey) -> Void)?
  /// Called whenever an overlay appeared, went away or changed its place in
  /// the stacking order, so the pointer bridge can read the levels again.
  var onChange: (() -> Void)?

  /// How long a still may take before the step is refused (decision R23).
  static let stillLimit: TimeInterval = 1
  /// How long the first live frame may take.
  static let liveFrameLimit: TimeInterval = 1
  /// How often the list of windows a capture leaves out is replaced (decision R4).
  static let filterRefreshInterval: TimeInterval = 2

  /// A window's still, as it is drawn in a cover window.
  private struct Still {
    /// Carries the shadow and the on-screen frame.
    let container: CALayer
    /// The image itself. Its scale is what a transition animates.
    let image: CALayer
    /// The zoom the window had when the still was taken.
    let percent: Int
    /// Where the still is on screen, in global coordinates.
    var frame: CGRect
    /// The real display the still is drawn on.
    let displayBounds: CGRect
    /// The level whose live picture stands still while this still is up. A
    /// window on its way out is resized and moved on the level's display
    /// first, and the picture must not show that.
    var frozen: LevelPicture?
    /// The zoom the still's image is animated to, over the zoom it was taken at.
    var scale: CGFloat = 1
    /// Counts the steps that used this still. A step that starts while the
    /// one before is still settling keeps the still, and the end of the
    /// older step's animation must not take it away under the newer one:
    /// that end removes the still only when the count is the one it saw.
    var claim = 0
  }

  private let lock = NSLock()
  /// Serializes capture creation, so a prepare and a present cannot start two captures of one level.
  private let pictureCreationLock = NSLock()
  /// The live pictures of levels in use. Guarded by `lock`.
  private var pictures: [LevelKey: LevelPicture] = [:]
  /// Running captures of levels that are empty for the moment. They are kept
  /// while anything is zoomed so a step back does not pay ScreenCaptureKit's
  /// startup again; `sync([])` ends them when the zoom session is over.
  private var dormantPictures: [LevelKey: LevelPicture] = [:]
  /// Main thread only.
  private var stills: [WindowID: Still] = [:]
  /// One click-through window per real display that carries the stills. Main thread only.
  private var coverWindows: [CGDirectDisplayID: NSWindow] = [:]
  private let imageContext = CIContext()
  private let background = DispatchQueue(label: "io.laststance.multi-scale.presenter", qos: .userInitiated)
  private var filterTimer: DispatchSourceTimer?

  // MARK: PresentationPort

  func cover(_ windows: [CoverRequest]) throws {
    let started = Date()
    defer { Log.info("stills of \(windows.count) windows after \(Self.milliseconds(since: started)) ms") }
    let deadline = Date().addingTimeInterval(Self.stillLimit)
    // A window that is still covered keeps its still: it shows the picture
    // from before the steps that are being merged. The still is claimed by
    // this step, and shown in full again if the step before was fading it.
    let covered: Set<WindowID> = onMain {
      for request in windows where stills[request.window] != nil { reclaimStill(of: request.window) }
      return Set(stills.keys)
    }
    let wanted = windows.filter { !covered.contains($0.window) }
    guard !wanted.isEmpty else { return }

    var taken: [(request: CoverRequest, image: CGImage, percent: Int, frame: CGRect)] = []
    var onRealDisplay: [CoverRequest] = []
    for request in wanted {
      // A window that is already zoomed: its still is a piece of the live picture.
      if let picture = picture(showing: request.window) {
        let visible = request.onScreenFrame.intersection(picture.geometry.realUsable)
        if !visible.isEmpty, let image = picture.still(of: picture.geometry.toVirtual(visible), context: imageContext) {
          taken.append((request, image, picture.key.percent, visible))
          continue
        }
      }
      onRealDisplay.append(request)
    }
    if !onRealDisplay.isEmpty {
      let content = try shareableContent(until: deadline)
      for (request, image) in try screenshots(of: onRealDisplay, in: content, until: deadline) {
        taken.append((request, image, ZoomSteps.base, request.onScreenFrame))
      }
    }

    onMain {
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      for item in taken { addStill(of: item.request.window, image: item.image, percent: item.percent, frame: item.frame) }
      CATransaction.commit()
      CATransaction.flush()
      for item in taken {
        guard let target = item.request.targetFrame else { continue }
        beginStill(item.request.window, onto: target)
      }
    }
    // One refresh of the display: the stills are on screen before any window moves.
    usleep(20_000)
  }

  func uncover() {
    // The step was refused: each still nudges and goes away.
    onMain {
      for window in Array(stills.keys) { nudge(window) }
    }
  }

  func settle() {
    onMain {
      discardStillsOfClosedWindows()
      for (window, still) in stills {
        // The picture shrinks back onto the window, which is already in place
        // under it. The still's own frame is used, not the window list's: the
        // list can still report a place the window passed through.
        settle(window, onto: still.frame, ratio: CGFloat(ZoomSteps.base) / CGFloat(still.percent), fading: true, over: nil)
      }
    }
  }

  /// Which of the three things a live picture needs is missing, for the
  /// failure message: a frame from the capture, the window on the level's
  /// display, or the window in the frame. They have different causes (Screen
  /// Recording, an app that did not move, a display that is not where the
  /// level thinks it is), and "no live frame" alone names none of them.
  ///
  /// - Parameters:
  ///   - windows: The windows that were to be revealed.
  ///   - frames: The ones that were seen in the picture.
  private static func whatIsMissing(
    of windows: [WindowID], seen frames: [WindowID: CGRect], level: LevelSnapshot, picture: LevelPicture
  ) -> String {
    guard picture.hasFrame else { return "the capture delivered no frame" }
    for window in windows where frames[window] == nil {
      guard let frame = WindowServer.window(window)?.frame else { return "a window is no longer there" }
      if !level.geometry.virtualBounds.contains(CGPoint(x: frame.midX, y: frame.midY)) {
        return "a window did not arrive on the level's display"
      }
    }
    return "the frames show nothing where a window is"
  }

  func prepare(level: LevelSnapshot) {
    background.async { [weak self] in
      guard let self else { return }
      guard let picture = try? picture(for: level, until: Date().addingTimeInterval(Self.liveFrameLimit)) else { return }
      picture.update(level)
      refreshFiltersSoon(force: true)
    }
  }

  func present(level: LevelSnapshot, revealing: [WindowID]) throws {
    // Starting a capture can take seconds; its end is a sign of life of the engine.
    defer { EngineProgress.mark() }
    let started = Date()
    let deadline = Date().addingTimeInterval(Self.liveFrameLimit)
    let picture = try picture(for: level, until: deadline)
    let pictureReady = Self.milliseconds(since: started)
    picture.update(level)
    refreshFiltersSoon()
    guard !revealing.isEmpty else {
      // A picture that was made just now, for a window its app opened by
      // itself, has no still to take the place of. It has to come onto the
      // screen all the same: nothing else would ever put it there, and the
      // window, which is on the level's display by now, would be seen nowhere.
      onMain {
        if !picture.window.isVisible { placeInStack(picture) }
        discardStillsOfClosedWindows()
      }
      onChange?()
      return
    }

    // The stills are replaced only by a live frame that shows each window in place.
    var frames: [WindowID: CGRect] = [:]
    while true {
      frames = [:]
      // A window that closed since the step began never shows a frame. The
      // step goes on for the others, as it does when a window closes while
      // it is placed: waiting for it would undo the whole step.
      var gone = 0
      for window in revealing {
        guard let frame = WindowServer.window(window)?.frame else {
          if WindowServer.isGone(window) { gone += 1 }
          continue
        }
        // The centre alone would fail a window whose centre is transparent:
        // probe towards the corners and the title bar too — any one point
        // showing content is the window revealed (issue #18).
        let center = CGPoint(x: frame.midX, y: frame.midY)
        if level.geometry.virtualBounds.contains(center),
          RevealProbe.points(for: frame, usable: level.geometry.virtualUsable).contains(where: { picture.showsContent(at: $0) })
        {
          frames[window] = frame
        }
      }
      if frames.count == revealing.count - gone { break }
      guard Date() < deadline else {
        let why = Self.whatIsMissing(of: revealing, seen: frames, level: level, picture: picture)
        throw PresentationError.captureFailed("no live frame arrived within \(Int(Self.liveFrameLimit)) second: \(why)")
      }
      usleep(4_000)
    }

    Log.info(
      "live picture of the \(level.key.percent)% level: capture ready after \(pictureReady) ms, windows shown after \(Self.milliseconds(since: started)) ms")
    onMain {
      placeInStack(picture)
      for (window, frame) in frames {
        guard let still = stills[window] else { continue }
        let target = level.geometry.toReal(frame)
        settle(window, onto: target, ratio: CGFloat(level.key.percent) / CGFloat(still.percent), fading: false, over: picture)
      }
      discardStillsOfClosedWindows()
    }
    onChange?()
  }

  /// Takes a level's new set of apps and windows without showing anything.
  ///
  /// The engine presents a level when a window joins it, but not when one
  /// leaves: a reset moves the window home and that is all. A picture that
  /// kept its old members would be brought to the front when the app that
  /// left is activated, and would lend its content to a still of a window
  /// that is no longer on it. Called on the engine's queue with every new state.
  func sync(_ levels: [LevelSnapshot]) {
    if levels.isEmpty { retireDormantPictures() }
    var changed = false
    for picture in allPictures() {
      guard let level = levels.first(where: { $0.key == picture.key }), level != picture.level else { continue }
      picture.update(level)
      changed = true
    }
    // The windows a capture leaves out depend on the level's members.
    if changed { refreshFiltersSoon() }
  }

  func dismiss(level key: LevelKey) {
    lock.lock()
    let picture = pictures.removeValue(forKey: key)
    if let picture { dormantPictures[key] = picture }
    let none = pictures.isEmpty
    lock.unlock()
    guard let picture else { return }
    onMain { picture.window.orderOut(nil) }
    if none { stopFilterTimer() }
    onChange?()
  }

  /// Stops and removes every dormant capture.
  private func retireDormantPictures() {
    lock.lock()
    let dormant = Array(dormantPictures.values)
    dormantPictures = [:]
    lock.unlock()
    for picture in dormant {
      picture.stop()
      retire(picture)
    }
  }

  /// Takes a picture's overlay off the screen. The picture itself goes when
  /// its capture has stopped; it hands its window to the main thread then.
  private func retire(_ picture: LevelPicture) {
    onMain { picture.close() }
  }

  private static func milliseconds(since start: Date) -> Int {
    Int(Date().timeIntervalSince(start) * 1000)
  }

  // MARK: For the interface and the pointer bridge

  /// A level's overlay, for the pointer bridge.
  struct Overlay {
    let level: LevelSnapshot
    /// The overlay's window number.
    let window: Int
    /// The windows the level's capture leaves out right now, by number
    /// (``LevelPicture/windowsLeftOut``).
    let leftOut: Set<Int>
  }

  /// The overlays that exist now. May be called on any thread.
  func overlays() -> [Overlay] {
    let all = allPictures()
    return onMain {
      all.map { Overlay(level: $0.level, window: $0.window.windowNumber, leftOut: Set($0.windowsLeftOut.map { Int($0) })) }
    }
  }

  /// Brings the overlay of each level an app is zoomed at to the front,
  /// because the app was activated (the model's stacking rule). Main thread only.
  func appActivated(pid: Int32) {
    var changed = false
    for picture in allPictures() where picture.level.pids.contains(pid) {
      picture.window.orderFrontRegardless()
      changed = true
    }
    if changed { onChange?() }
  }

  /// Nudges the picture of the levels an app is zoomed at: the app refused a
  /// zoom step before anything moved, so there is no still to nudge. A level
  /// that also shows another app stays still: that app refused nothing.
  /// Main thread only.
  func nudge(pid: Int32) {
    guard !DisplayOptions.current.reduceMotion else { return }
    for picture in allPictures() where picture.level.pids == [pid] { picture.nudge() }
  }

  /// Stops every capture and removes every overlay and still. Called before the agent ends.
  func removeAll() {
    lock.lock()
    let all = Array(pictures.values) + Array(dormantPictures.values)
    pictures = [:]
    dormantPictures = [:]
    lock.unlock()
    stopFilterTimer()
    for picture in all { picture.stop() }
    onMain {
      for picture in all { picture.close() }
      for window in Array(stills.keys) { removeStill(window) }
    }
  }

  // MARK: Live pictures

  private func allPictures() -> [LevelPicture] {
    lock.lock()
    defer { lock.unlock() }
    return Array(pictures.values)
  }

  private func picture(showing window: WindowID) -> LevelPicture? {
    allPictures().first { $0.level.windows.contains(window) }
  }

  /// The picture of a level, started when it does not run yet.
  private func picture(for level: LevelSnapshot, until deadline: Date) throws -> LevelPicture {
    pictureCreationLock.lock()
    defer { pictureCreationLock.unlock() }
    lock.lock()
    let existing = pictures[level.key]
    lock.unlock()
    if let existing {
      // The same level on the same display with the same size keeps its
      // capture, as long as that capture still runs.
      if existing.virtualDisplayID == level.virtualDisplayID, existing.geometry == level.geometry, existing.isRunning { return existing }
      dismiss(level: level.key)
    }
    lock.lock()
    let dormant = dormantPictures[level.key]
    lock.unlock()
    if let dormant {
      if dormant.virtualDisplayID == level.virtualDisplayID, dormant.geometry == level.geometry, dormant.isRunning {
        lock.lock()
        dormantPictures[level.key] = nil
        pictures[level.key] = dormant
        lock.unlock()
        startFilterTimer()
        return dormant
      }
      lock.lock()
      dormantPictures[level.key] = nil
      lock.unlock()
      dormant.stop()
      retire(dormant)
    }

    let content = try shareableContent(until: deadline)
    let picture: LevelPicture = onMain { LevelPicture(level: level) }
    // A list the capture took changes what the picture shows.
    picture.onListTaken = { [weak self] in self?.onChange?() }
    picture.onEnded = { [weak self, weak picture] reason in
      Log.error("the capture of the \(level.key.percent)% level ended: \(reason)")
      guard let self, let picture else { return }
      // Only the picture that is the level's now speaks for the level. An
      // older one that ends after it was replaced must not take the new
      // one's windows off their level.
      lock.lock()
      let current = pictures[level.key] === picture
      lock.unlock()
      guard current else { return }
      onCaptureEnded?(level.key)
    }
    do {
      try picture.start(content: content, until: deadline)
    } catch {
      // It never showed anything, but it has a window to let go of.
      retire(picture)
      throw error
    }
    lock.lock()
    pictures[level.key] = picture
    lock.unlock()
    // A capture can end between its start and this line. Its word about
    // that was not taken then, because the picture was not the level's yet.
    // So it is asked now: from here on its end reaches the engine, and
    // before here it fails the presentation.
    guard picture.isRunning else {
      lock.lock()
      if pictures[level.key] === picture { pictures[level.key] = nil }
      lock.unlock()
      retire(picture)
      throw PresentationError.captureFailed(Strings.Failures.captureEndedAtStart)
    }
    startFilterTimer()
    return picture
  }

  /// Puts a level's overlay where its apps are in the stacking order.
  private func placeInStack(_ picture: LevelPicture) {
    let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
    if let front, picture.level.pids.contains(front) {
      picture.window.orderFrontRegardless()
      return
    }
    // The zoomed app is not in front: its picture goes right behind the front app's first window.
    let behind = WindowServer.onScreenWindows().first { $0.owner == front && $0.layer == 0 }
    if let behind {
      picture.window.order(.below, relativeTo: Int(behind.id))
    } else {
      picture.window.orderFrontRegardless()
    }
  }

  // MARK: The list of windows a capture leaves out

  private func startFilterTimer() {
    lock.lock()
    defer { lock.unlock() }
    guard filterTimer == nil else { return }
    let timer = DispatchSource.makeTimerSource(queue: background)
    timer.schedule(deadline: .now() + Self.filterRefreshInterval, repeating: Self.filterRefreshInterval)
    timer.setEventHandler { [weak self] in self?.refreshFilters() }
    timer.resume()
    filterTimer = timer
  }

  private func stopFilterTimer() {
    lock.lock()
    filterTimer?.cancel()
    filterTimer = nil
    lock.unlock()
  }

  /// A level's apps changed: the list is replaced without waiting for the timer.
  private func refreshFiltersSoon(force: Bool = false) {
    background.async { [weak self] in self?.refreshFilters(force: force) }
  }

  private func refreshFilters(force: Bool = false) {
    let all = allPictures()
    guard !all.isEmpty, let content = try? shareableContent(until: Date().addingTimeInterval(1)) else { return }
    for picture in all { picture.refreshFilter(content: content, force: force) }
  }

  // MARK: ScreenCaptureKit

  /// The displays and on-screen windows that can be captured.
  private func shareableContent(until deadline: Date) throws -> SCShareableContent {
    let done = DispatchSemaphore(value: 0)
    var result: Result<SCShareableContent, Error>?
    SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { content, error in
      if let content {
        result = .success(content)
      } else {
        result = .failure(error ?? PresentationError.captureFailed("the list of windows is empty"))
      }
      done.signal()
    }
    guard done.wait(timeout: .now() + max(0.05, deadline.timeIntervalSinceNow)) == .success, let result else {
      throw PresentationError.captureFailed("the list of windows did not arrive in time")
    }
    switch result {
    case .success(let content): return content
    case .failure(let error): throw PresentationError.captureFailed(error.localizedDescription)
    }
  }

  /// A still of each window, taken from the window itself, all at once.
  private func screenshots(
    of requests: [CoverRequest], in content: SCShareableContent, until deadline: Date
  ) throws -> [(CoverRequest, CGImage)] {
    let group = DispatchGroup()
    let results = NSLock()
    var images: [WindowID: CGImage] = [:]
    var failure: String?
    for request in requests {
      guard let window = content.windows.first(where: { $0.windowID == request.window }) else {
        throw PresentationError.captureFailed("a window to cover is not on screen")
      }
      let filter = SCContentFilter(desktopIndependentWindow: window)
      let configuration = SCStreamConfiguration()
      let scale = CGFloat(filter.pointPixelScale)
      configuration.width = Int(window.frame.width * scale)
      configuration.height = Int(window.frame.height * scale)
      configuration.showsCursor = false
      // Without the shadow the image is exactly the window's frame.
      configuration.ignoreShadowsSingleWindow = true
      configuration.backgroundColor = .clear
      group.enter()
      SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
        results.lock()
        if let image { images[request.window] = image } else { failure = error?.localizedDescription ?? "no image" }
        results.unlock()
        group.leave()
      }
    }
    guard group.wait(timeout: .now() + max(0.05, deadline.timeIntervalSinceNow)) == .success else {
      throw PresentationError.captureFailed("no still within \(Int(Self.stillLimit)) second")
    }
    results.lock()
    defer { results.unlock() }
    if let failure { throw PresentationError.captureFailed(failure) }
    return requests.compactMap { request in images[request.window].map { (request, $0) } }
  }

  // MARK: Stills (main thread)

  /// Takes a still that an earlier step left for a new step. Main thread only.
  ///
  /// The earlier step's animation is cut short: its end would otherwise
  /// remove the still, or leave it faded out, in the middle of the new step.
  private func reclaimStill(of window: WindowID) {
    guard var still = stills[window] else { return }
    still.claim += 1
    stills[window] = still
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    still.container.removeAllAnimations()
    still.image.removeAllAnimations()
    still.container.opacity = 1
    CATransaction.commit()
  }

  /// The click-through window that carries the stills on one real display.
  private func coverWindow(for display: CGDirectDisplayID, bounds: CGRect) -> NSWindow {
    let frame = WindowServer.appKit(bounds)
    if let window = coverWindows[display] {
      // A display keeps its number through a change of resolution or of
      // place: the window made for it earlier has to follow.
      if window.frame != frame {
        window.setFrame(frame, display: false)
        window.contentView?.frame = NSRect(origin: .zero, size: frame.size)
      }
      return window
    }
    let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    window.level = .normal
    window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    window.setFrame(frame, display: false)
    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    window.contentView = view
    coverWindows[display] = window
    return window
  }

  private func addStill(of window: WindowID, image: CGImage, percent: Int, frame: CGRect) {
    let center = CGPoint(x: frame.midX, y: frame.midY)
    let screens = NSScreen.screens.compactMap { screen -> (CGDirectDisplayID, CGRect)? in
      guard let id = DisplayAdapter.displayID(of: screen), DisplayAdapter.isReal(id) else { return nil }
      return (id, CGDisplayBounds(id))
    }
    guard let (display, bounds) = screens.first(where: { $0.1.contains(center) }) ?? screens.first else { return }
    let cover = coverWindow(for: display, bounds: bounds)

    let container = CALayer()
    container.frame = WindowServer.layerRect(frame, in: bounds)
    // The still has no shadow of its own; this stands in for the window's.
    container.shadowOpacity = 0.3
    container.shadowRadius = 18
    container.shadowOffset = CGSize(width: 0, height: -8)
    container.shadowPath = CGPath(roundedRect: container.bounds, cornerWidth: 10, cornerHeight: 10, transform: nil)

    let clip = CALayer()
    clip.frame = container.bounds
    clip.masksToBounds = true
    clip.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]

    let picture = CALayer()
    picture.contents = image
    picture.contentsGravity = .resize
    // Anchored at the top-left corner: that is where a zoom grows from.
    picture.anchorPoint = CGPoint(x: 0, y: 1)
    picture.bounds = CGRect(origin: .zero, size: frame.size)
    picture.position = CGPoint(x: 0, y: frame.height)
    picture.autoresizingMask = [.layerMinYMargin, .layerMaxXMargin]

    clip.addSublayer(picture)
    container.addSublayer(clip)
    cover.contentView?.layer?.addSublayer(container)
    var still = Still(container: container, image: picture, percent: percent, frame: frame, displayBounds: bounds)
    if let shown = self.picture(showing: window) {
      shown.freeze()
      still.frozen = shown
    }
    stills[window] = still

    // Right above what it covers: the window itself, or the overlay that shows it.
    let below = self.picture(showing: window)?.window.windowNumber ?? Int(window)
    cover.order(.above, relativeTo: below)
  }

  /// Removes the stills of windows that no longer exist. Main thread only.
  ///
  /// A window can close in the middle of a step. The engine goes on with the
  /// others, and nothing ever settles the still of the one that is gone: its
  /// picture would stay on the desktop, over whatever is there, and keep
  /// its level's live picture frozen.
  private func discardStillsOfClosedWindows() {
    // Gone for certain: a list that could not be read is no reason to take a still down.
    for window in Array(stills.keys) where WindowServer.isGone(window) { removeStill(window) }
  }

  private func removeStill(_ window: WindowID) {
    guard let still = stills.removeValue(forKey: window) else { return }
    still.container.removeFromSuperlayer()
    // The picture moves again, starting with its newest frame: the window has left it.
    still.frozen?.unfreeze()
    // A cover window without stills leaves the screen.
    for (_, cover) in coverWindows where cover.contentView?.layer?.sublayers?.isEmpty ?? true {
      cover.orderOut(nil)
    }
  }

  /// Starts a still toward the frame the step means to show. The still stays
  /// on screen at the end: only the live picture may remove it.
  private func beginStill(_ window: WindowID, onto target: CGRect) {
    guard var still = stills[window], still.frame.width > 0, !DisplayOptions.current.reduceMotion else { return }
    let ratio = target.width / still.frame.width
    guard ratio.isFinite, ratio > 0, abs(ratio - 1) > 0.01 else { return }
    still.frame = target
    still.scale = ratio
    stills[window] = still
    CATransaction.begin()
    CATransaction.setAnimationDuration(Tokens.Motion.zoom)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    still.container.frame = WindowServer.layerRect(target, in: still.displayBounds)
    still.container.shadowPath = CGPath(
      roundedRect: CGRect(origin: .zero, size: target.size), cornerWidth: 10, cornerHeight: 10, transform: nil)
    still.image.transform = CATransform3DMakeScale(ratio, ratio, 1)
    CATransaction.commit()
  }

  /// Moves a still onto the frame its window has now, scaling its content, and removes it.
  ///
  /// - Parameters:
  ///   - window: The window whose still it is.
  ///   - target: The on-screen frame after the step.
  ///   - ratio: The new zoom over the zoom the still was taken at.
  ///   - fading: Whether the still fades while it scales. A reset fades onto
  ///     the real window; so does a zoom-out, whose still cannot fill the frame.
  ///   - picture: The live picture under the still, if any.
  private func settle(_ window: WindowID, onto target: CGRect, ratio: CGFloat, fading: Bool, over picture: LevelPicture?) {
    guard var still = stills[window] else { return }
    // The still already reached this frame while the capture started: the
    // live picture underneath can replace it now, without a second animation.
    if abs(still.frame.minX - target.minX) < 1, abs(still.frame.minY - target.minY) < 1,
      abs(still.frame.width - target.width) < 1, abs(still.frame.height - target.height) < 1,
      abs(still.scale - ratio) < 0.02
    {
      removeStill(window)
      return
    }
    let fades = fading || ratio < 1 || DisplayOptions.current.reduceMotion
    // A growing still hides the new picture under it until it is done, so the two never mix.
    if !fades { picture?.blank(target) }
    still.frame = target
    still.scale = ratio
    stills[window] = still
    if fades {
      // The stand-in shadow fills the whole frame. Under an image that shrinks
      // or fades it would show as a dark area, so it goes first.
      CATransaction.begin()
      CATransaction.setDisableActions(true)
      still.container.shadowOpacity = 0
      CATransaction.commit()
    }

    CATransaction.begin()
    CATransaction.setAnimationDuration(DisplayOptions.current.reduceMotion ? Tokens.Motion.zoomReduced : Tokens.Motion.zoom)
    CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
    CATransaction.setCompletionBlock { [weak self] in
      // A newer step may have replaced this still with another one, or
      // taken this very one for itself.
      if let current = self?.stills[window], current.container === still.container, current.claim == still.claim {
        self?.removeStill(window)
      }
      if !fades { picture?.unblank(target) }
    }
    if DisplayOptions.current.reduceMotion {
      // No scaling: the still only fades into what is under it.
      still.container.opacity = 0
    } else {
      still.container.frame = WindowServer.layerRect(target, in: still.displayBounds)
      still.container.shadowPath = CGPath(
        roundedRect: CGRect(origin: .zero, size: target.size), cornerWidth: 10, cornerHeight: 10, transform: nil)
      still.image.transform = CATransform3DMakeScale(ratio, ratio, 1)
      if fades { still.container.opacity = 0 }
    }
    CATransaction.commit()
  }

  /// The refusal: the still moves 4 points aside and back, then goes away.
  private func nudge(_ window: WindowID) {
    guard let still = stills[window] else { return }
    guard !DisplayOptions.current.reduceMotion else {
      removeStill(window)
      return
    }
    CATransaction.begin()
    CATransaction.setCompletionBlock { [weak self] in
      if let current = self?.stills[window], current.container === still.container, current.claim == still.claim {
        self?.removeStill(window)
      }
    }
    let animation = CAKeyframeAnimation(keyPath: "position.x")
    animation.values = [0, Tokens.Size.refusalNudge, 0]
    animation.keyTimes = [0, 0.4, 1]
    animation.isAdditive = true
    animation.duration = Tokens.Motion.refusalNudge
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    still.container.add(animation, forKey: "nudge")
    CATransaction.commit()
  }
}
