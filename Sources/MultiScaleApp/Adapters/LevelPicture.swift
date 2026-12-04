import AppKit
import CoreImage
import MultiScaleCore
import QuartzCore
import ScreenCaptureKit

/// The live picture of one level: a capture of its virtual display, drawn
/// scaled into a click-through window over the real display's usable area.
///
/// The presenter owns one per level. The window and its layers belong to the
/// main thread; frames arrive on a queue of their own.
final class LevelPicture: NSObject, SCStreamOutput, SCStreamDelegate {
  let key: LevelKey
  let virtualDisplayID: UInt32
  /// The level's geometry as last published. macOS can move the virtual
  /// display; the picture follows the same update as the pointer bridge.
  var geometry: LevelGeometry { level.geometry }
  /// The overlay. Main thread only.
  let window: NSWindow

  /// Called off the main thread when the capture ended although nobody stopped it.
  var onEnded: ((String) -> Void)?

  private let live = CALayer()
  /// The frame the live layer shows. Main thread only.
  private var shown: HeldSurface?
  /// On-screen rectangles the live picture leaves blank during a transition. Main thread only.
  private var blanked: [CGRect] = []
  private let frames = DispatchQueue(label: "io.laststance.multi-scale.frames", qos: .userInteractive)
  private let lock = NSLock()
  // Guarded by `lock`.
  private var snapshot: LevelSnapshot
  private var latest: HeldSurface?
  private var stream: SCStream?
  private var endedOnPurpose = false
  /// Whether ``start(content:until:)`` gave up before the capture had started.
  private var abandoned = false
  /// How many stills are up for windows of this level.
  private var freezes = 0
  /// The windows the running capture leaves out, as last given to it.
  private var leftOut: Set<CGWindowID> = []
  /// The windows that the picture on screen leaves out: ``leftOut``, except
  /// while the picture stands still (``freeze()``). A list the capture takes
  /// meanwhile changes nothing that is seen, so it must not change where a
  /// click goes either; it is taken over when the picture moves again.
  private var shownLeftOut: Set<CGWindowID> = []
  /// The list the capture has taken but the picture does not show yet: the
  /// first frame drawn with it is a frame or two behind the answer, and a
  /// click in between must still go by the list on screen (issue #35). Taken
  /// over when the first frame after the answer is shown, or a tenth of a
  /// second later at the latest — an idle frame after the answer already
  /// means the picture is the new list's.
  private var pendingAdoption: Set<CGWindowID>?
  /// The fallback that takes a pending list over when no frame comes.
  private var adoptionWork: DispatchWorkItem?
  /// Called, on a thread of the capture's or on the main thread, when the
  /// picture on screen leaves out other windows than before: the pointer
  /// bridge has to hear of it (``windowsLeftOut``).
  var onListTaken: (() -> Void)?
  /// The list that was sent to the capture last, answered or not. A new
  /// list is compared with this one: compared with the list in force, a
  /// second request for the old list would be dropped while a newer one is
  /// still on its way, and the capture would end up with the wrong one.
  private var askedFor: Set<CGWindowID>?
  /// Whether the capture ended by itself. A stream that ended is never
  /// taken for a running one.
  private var ended = false
  /// New lists of windows the capture has not answered yet.
  private var updatesUnanswered = 0
  /// How many lists were sent in all. It tells the newest request from an
  /// older one that asked for the same list.
  private var updatesSent = 0
  /// Whether the overlay was removed. Frames that still arrive are dropped:
  /// a capture can deliver one while its stop waits for an answer.
  private var closed = false
  /// The stream whose stop waits for those answers: see ``stop()``.
  private var stopOwed: SCStream?
  /// How long a stop waits for the answer to a new list of windows, in seconds.
  static let answerLimit: TimeInterval = 2
  /// `MULTI_SCALE_TRACE_FRAMES=1` logs every five seconds how many frames
  /// arrived: with a still window there should be none with a new picture.
  private let traceFrames = ProcessInfo.processInfo.environment["MULTI_SCALE_TRACE_FRAMES"] == "1"
  // Touched on the `frames` queue only.
  private var framesWithPicture = 0
  private var framesWithout = 0
  private var framesCountedSince = ProcessInfo.processInfo.systemUptime
  /// What the newest frame says has changed, for the trace.
  private var lastChanged = ""

  /// Creates the overlay. Main thread only.
  init(level: LevelSnapshot) {
    key = level.key
    virtualDisplayID = level.virtualDisplayID
    snapshot = level

    let frame = WindowServer.appKit(level.geometry.realUsable)
    window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    // The overlay can never be in the way of a click (the model's stacking rule).
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    // An ordinary window in the real stacking order, on every desktop of its display.
    window.level = .normal
    window.collectionBehavior = [.canJoinAllSpaces, .transient, .ignoresCycle]
    window.setFrame(frame, display: false)

    let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
    view.wantsLayer = true
    window.contentView = view
    live.frame = view.bounds
    live.contentsGravity = .resize
    live.magnificationFilter = .linear
    live.minificationFilter = .linear
    view.layer?.addSublayer(live)
    super.init()
  }

  deinit {
    // A window must be let go on the main thread, and the last reference to
    // a picture can end anywhere: the stream keeps its output until it has
    // stopped, and lets go of it on a thread of its own.
    let window = window
    if !Thread.isMainThread { DispatchQueue.main.async { _ = window } }
  }

  /// The level as last presented.
  var level: LevelSnapshot {
    lock.lock()
    defer { lock.unlock() }
    return snapshot
  }

  /// Takes the level's new set of apps and windows.
  func update(_ level: LevelSnapshot) {
    lock.lock()
    snapshot = level
    lock.unlock()
  }

  // MARK: Capture

  /// Starts the capture and waits until it runs.
  ///
  /// - Parameters:
  ///   - content: A fresh list of displays and windows.
  ///   - deadline: When to give up.
  /// - Throws: ``PresentationError`` when the display is not listed or the
  ///   capture does not start.
  func start(content: SCShareableContent, until deadline: Date) throws {
    guard let display = content.displays.first(where: { $0.displayID == virtualDisplayID }) else {
      throw PresentationError.captureFailed("the level's display is not available for capture")
    }
    let configuration = SCStreamConfiguration()
    // Only the usable area: the virtual display's own menu bar is not part of the picture.
    configuration.sourceRect = CGRect(
      x: geometry.virtualUsable.minX - geometry.virtualBounds.minX, y: geometry.virtualUsable.minY - geometry.virtualBounds.minY,
      width: geometry.virtualUsable.width, height: geometry.virtualUsable.height)
    // The display is HiDPI: two pixels per point.
    configuration.width = Int(geometry.virtualUsable.width * 2)
    configuration.height = Int(geometry.virtualUsable.height * 2)
    configuration.pixelFormat = kCVPixelFormatType_32BGRA
    // The tool draws the cursor itself, at its normal size.
    configuration.showsCursor = false
    configuration.queueDepth = 3
    configuration.minimumFrameInterval = CMTime(value: 1, timescale: 120)
    // Where no window is, the picture is transparent.
    configuration.backgroundColor = .clear
    configuration.colorSpaceName = CGColorSpace.sRGB
    configuration.capturesAudio = false

    let (filter, excluded) = filter(display: display, content: content)
    lock.lock()
    leftOut = excluded
    shownLeftOut = excluded
    lock.unlock()
    let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
    do {
      try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: frames)
    } catch {
      throw PresentationError.captureFailed(error.localizedDescription)
    }
    let started = DispatchSemaphore(value: 0)
    var failure: Error?
    var startCompleted = false
    stream.startCapture { [self] error in
      failure = error
      lock.lock()
      startCompleted = true
      let wasAbandoned = abandoned
      lock.unlock()
      started.signal()
      // The start was given up on before it finished. A stream cannot be
      // stopped before it runs, so it is stopped here, once it does: left
      // alone it would deliver frames to nobody and, when it ended, report
      // the end of a capture that a newer picture of the same level may own.
      if wasAbandoned, error == nil { stream.stopCapture { _ in } }
    }
    guard started.wait(timeout: .now() + max(0.05, deadline.timeIntervalSinceNow)) == .success else {
      // Under the same lock as the completion: one of the two sees the other
      // and stops the stream, whichever comes first.
      lock.lock()
      abandoned = true
      endedOnPurpose = true
      let completed = startCompleted
      lock.unlock()
      if completed { stream.stopCapture { _ in } }
      throw PresentationError.captureFailed("the capture did not start in time")
    }
    if let failure { throw PresentationError.captureFailed(failure.localizedDescription) }
    lock.lock()
    // The capture can end between its start and this line (the display went
    // away). Kept as running, the picture would be used again with its last
    // frame for ever.
    let endedAlready = ended
    if !endedAlready { self.stream = stream }
    lock.unlock()
    if endedAlready { throw PresentationError.captureFailed(Strings.Failures.captureEndedAtStart) }
  }

  /// Whether the capture runs. A stream that ended by itself does not come
  /// back: its picture shows its last frame for ever, so the presenter makes
  /// a new one instead of using it again.
  var isRunning: Bool {
    lock.lock()
    defer { lock.unlock() }
    return stream != nil
  }

  /// The windows the picture on screen leaves out: the list the capture has
  /// in force, not one that is on its way to it, and while the picture
  /// stands still the list it stood still with. Read by the pointer bridge
  /// through ``Presenter/overlays()``, so that a click goes to what the
  /// picture shows. May be called on any thread.
  ///
  /// The picture itself trails the capture by a frame or two, as it trails
  /// the windows: between the capture's answer and the first frame drawn
  /// with the new list, the list is ahead of the picture by that much.
  var windowsLeftOut: Set<CGWindowID> {
    lock.lock()
    defer { lock.unlock() }
    return shownLeftOut
  }

  /// Replaces the list of windows the running capture leaves out.
  ///
  /// - Parameter force: Sends the list even when it did not change. A filter
  ///   round trip wakes a capture that is otherwise showing an empty display.
  func refreshFilter(content: SCShareableContent, force: Bool = false) {
    guard isRunning, let display = content.displays.first(where: { $0.displayID == virtualDisplayID }) else { return }
    let (filter, excluded) = filter(display: display, content: content)
    // Under one lock with ``stop()``: a stop either sees this list as
    // unanswered and waits, or has taken the stream and the list is not sent.
    lock.lock()
    // The same windows as before: the capture already leaves them out. A new
    // filter costs a round trip to the capture and makes it send a frame,
    // which a still window should not cause.
    guard let stream, force || excluded != (askedFor ?? leftOut) else {
      lock.unlock()
      return
    }
    askedFor = excluded
    updatesUnanswered += 1
    updatesSent += 1
    let mine = updatesSent
    lock.unlock()
    // The picture is held until the answer: a stop may be waiting for it.
    stream.updateContentFilter(filter) { [self] error in
      lock.lock()
      updatesUnanswered -= 1
      // Only a list the capture took counts as given to it. After a refusal
      // the old list is still in force, and the next round tries again.
      // A picture that stands still shows the list it stood still with:
      // the bridge is told when it moves again (``unfreeze()``).
      if error == nil {
        leftOut = excluded
        if freezes == 0, shownLeftOut != excluded {
          // Not yet: the picture still shows the old list for a frame or two.
          // The bridge follows when the first frame after this answer is on
          // the layer, and after a tenth of a second in any case (issue #35).
          pendingAdoption = excluded
          adoptionWork?.cancel()
          let work = DispatchWorkItem { [weak self] in self?.adoptPendingList() }
          adoptionWork = work
          DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }
      } else if updatesSent == mine {
        // The newest request was refused: nothing is under way any more.
        // An older one that asked for the same list must not say so while
        // the newer one is still unanswered.
        askedFor = nil
      }
      let owed = updatesUnanswered == 0 ? stopOwed : nil
      if owed != nil { stopOwed = nil }
      lock.unlock()
      if let error {
        Log.error("the capture of the \(key.percent)% level did not take its new list of windows: \(error.localizedDescription)")
      }
      owed?.stopCapture { _ in }
    }
  }

  /// Stops the capture. The overlay stays until ``close()``.
  ///
  /// A stop never overtakes a new list of windows that the capture has not
  /// answered yet. Measured with ScreenCaptureKit alone (macOS 26.5.2,
  /// 2026-11-29): `stopCapture` right behind `updateContentFilter` left nine
  /// pipes open in `replayd`, the capture service, five times out of five,
  /// and they stayed open after the process had ended. With the stop sent
  /// after the answer, none stayed. `replayd` may hold 256 files: after 28
  /// such stops no capture on the Mac delivers a frame, for any app, until
  /// the user logs out. A change of level is exactly that order: the level
  /// that was left gets its new list, and is stopped a moment later.
  func stop() {
    lock.lock()
    endedOnPurpose = true
    let stream = self.stream
    self.stream = nil
    let waits = stream != nil && updatesUnanswered > 0
    if waits { stopOwed = stream }
    lock.unlock()
    guard let stream else { return }
    guard waits else {
      stream.stopCapture { _ in }
      return
    }
    // An answer that never comes must not keep the capture running for ever.
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.answerLimit) { [self] in
      lock.lock()
      let owed = stopOwed
      stopOwed = nil
      lock.unlock()
      if owed != nil { Log.error("the capture of the \(key.percent)% level did not answer its new list of windows; stopped without the answer") }
      owed?.stopCapture { _ in }
    }
  }

  /// Removes the overlay. Main thread only.
  func close() {
    window.orderOut(nil)
    // Nothing is shown any more: the frames go back to the stream's pool.
    live.contents = nil
    shown = nil
    lock.lock()
    closed = true
    latest = nil
    lock.unlock()
  }

  /// The filter for this level's display, and the numbers of the windows it leaves out.
  private func filter(display: SCDisplay, content: SCShareableContent) -> (filter: SCContentFilter, excluded: Set<CGWindowID>) {
    let level = self.level
    let excluded = content.windows.filter { window in
      guard window.frame.intersects(geometry.virtualBounds) else { return false }
      return PictureRule.isLeftOut(
        layer: window.windowLayer, owner: window.owningApplication?.processID ?? 0,
        bundleID: window.owningApplication?.bundleIdentifier, frame: window.frame, level: level)
    }
    return (SCContentFilter(display: display, excludingWindows: excluded), Set(excluded.map(\.windowID)))
  }

  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
    guard type == .screen, sampleBuffer.isValid,
      let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
      let status = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: status) == .complete,
      let buffer = sampleBuffer.imageBuffer, let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue()
    else {
      if traceFrames { countFrame(withPicture: false) }
      return
    }
    // A capture can hand over a whole frame although nothing on the display
    // changed (seen in a virtual machine: sixty a second for a still window).
    // It says so itself: the frame's list of changed rectangles is empty.
    // Such a frame is the picture that is already shown, so nothing is done
    // with it: no new surface is held and the layer is left alone.
    if let dirty = attachments.first?[.dirtyRects] as? [Any], dirty.isEmpty {
      if traceFrames { countFrame(withPicture: false) }
      // A frame after the capture's answer, however idle, was drawn with the
      // new list: the picture on screen is the new list's already (issue #35).
      adoptPendingList()
      return
    }
    if traceFrames {
      lastChanged = Self.describe(attachments.first?[.dirtyRects])
      countFrame(withPicture: true)
    }
    let held = HeldSurface(surface)
    lock.lock()
    // Not `stream == nil`: that is also true for a moment while a capture
    // starts, and its first frames count.
    guard !closed else {
      lock.unlock()
      return
    }
    latest = held
    let frozen = freezes > 0
    lock.unlock()
    // While a still covers one of the level's windows the picture stands still.
    guard !frozen else { return }
    // The block takes the newest frame when it runs, not this one: a main
    // thread that is busy for a moment then holds no frame back from the stream.
    DispatchQueue.main.async { [weak self] in self?.showLatest() }
  }

  /// Puts the newest frame on the live layer, unless the picture is frozen.
  /// Main thread only.
  private func showLatest() {
    lock.lock()
    let held = freezes > 0 ? nil : latest
    lock.unlock()
    guard let held, held !== shown else { return }
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    live.contents = held.surface
    CATransaction.commit()
    // The frame on screen stays out of the pool until the next one replaces it.
    shown = held
    // Drawn with the list the capture took last: the bridge may follow it now.
    adoptPendingList()
  }

  /// Takes the list the capture answered for over into what the picture on
  /// screen leaves out, and tells the pointer bridge. While the picture is
  /// frozen nothing is taken over: the still on screen decides where a click
  /// goes, and ``unfreeze()`` takes the list over when the picture moves again.
  private func adoptPendingList() {
    lock.lock()
    guard let pending = pendingAdoption, freezes == 0 else {
      lock.unlock()
      return
    }
    pendingAdoption = nil
    adoptionWork?.cancel()
    adoptionWork = nil
    let changed = shownLeftOut != pending
    shownLeftOut = pending
    lock.unlock()
    if changed {
      // The picture shows other windows from here on: the bridge follows.
      onListTaken?()
    }
  }

  /// Counts a frame for `MULTI_SCALE_TRACE_FRAMES` and logs the count every
  /// five seconds. Runs on the `frames` queue.
  private func countFrame(withPicture: Bool) {
    if withPicture { framesWithPicture += 1 } else { framesWithout += 1 }
    let now = ProcessInfo.processInfo.systemUptime
    guard now - framesCountedSince >= 5 else { return }
    let seconds = Int(now - framesCountedSince)
    Log.info(
      "frames of the \(key.percent)% level in \(seconds) s: \(framesWithPicture) with a new picture, \(framesWithout) without; "
        + "the newest changed \(lastChanged)")
    framesWithPicture = 0
    framesWithout = 0
    framesCountedSince = now
  }

  /// A frame's changed rectangles in a few words, for the trace: how many,
  /// and the rectangle that holds them all, in pixels of the picture.
  private static func describe(_ dirty: Any?) -> String {
    guard let list = dirty as? [Any] else { return "an unknown area (no list)" }
    let rects = list.compactMap { item -> CGRect? in
      guard let dictionary = item as? NSDictionary else { return nil }
      return CGRect(dictionaryRepresentation: dictionary as CFDictionary)
    }
    guard let first = rects.first else { return "\(list.count) areas of an unknown kind" }
    let all = rects.dropFirst().reduce(first) { $0.union($1) }
    return "\(rects.count) areas within (\(Int(all.minX)),\(Int(all.minY)) \(Int(all.width))x\(Int(all.height)))"
  }

  func stream(_ stream: SCStream, didStopWithError error: Error) {
    lock.lock()
    let onPurpose = endedOnPurpose
    self.stream = nil
    ended = true
    lock.unlock()
    // A capture that ends by itself (permission withdrawn, display gone) is reported.
    if !onPurpose { onEnded?(error.localizedDescription) }
  }

  // MARK: Reading the picture

  /// Whether the capture delivered a live frame at all.
  var hasFrame: Bool {
    lock.lock()
    defer { lock.unlock() }
    return latest != nil
  }

  /// Whether the last live frame shows something at a point of the virtual display.
  ///
  /// - Parameter point: In global coordinates.
  func showsContent(at point: CGPoint) -> Bool {
    lock.lock()
    let held = latest
    lock.unlock()
    guard let held else { return false }
    // Held until the read is over: see ``HeldSurface``.
    defer { withExtendedLifetime(held) {} }
    let surface = held.surface
    let width = IOSurfaceGetWidth(surface)
    let height = IOSurfaceGetHeight(surface)
    let usable = geometry.virtualUsable
    let x = Int((point.x - usable.minX) * CGFloat(width) / usable.width)
    let y = Int((point.y - usable.minY) * CGFloat(height) / usable.height)
    guard x >= 0, y >= 0, x < width, y < height else { return false }
    IOSurfaceLock(surface, .readOnly, nil)
    defer { IOSurfaceUnlock(surface, .readOnly, nil) }
    // BGRA: the fourth byte of a pixel is its alpha.
    let alpha = IOSurfaceGetBaseAddress(surface).load(fromByteOffset: y * IOSurfaceGetBytesPerRow(surface) + x * 4 + 3, as: UInt8.self)
    return alpha > 0
  }

  /// A copy of what the picture shows inside a frame of the virtual display.
  ///
  /// - Parameters:
  ///   - frame: In global coordinates, inside the usable area.
  ///   - context: The context that renders the copy.
  func still(of frame: CGRect, context: CIContext) -> CGImage? {
    lock.lock()
    let held = latest
    lock.unlock()
    guard let held else { return nil }
    // Held until the copy is made: see ``HeldSurface``.
    defer { withExtendedLifetime(held) {} }
    let surface = held.surface
    let width = CGFloat(IOSurfaceGetWidth(surface))
    let height = CGFloat(IOSurfaceGetHeight(surface))
    let usable = geometry.virtualUsable
    let scaleX = width / usable.width
    let scaleY = height / usable.height
    // Core Image measures y from the bottom edge.
    let crop = CGRect(
      x: (frame.minX - usable.minX) * scaleX, y: height - (frame.maxY - usable.minY) * scaleY, width: frame.width * scaleX,
      height: frame.height * scaleY
    ).integral.intersection(CGRect(x: 0, y: 0, width: width, height: height))
    guard !crop.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
    let image = CIImage(ioSurface: surface, options: [.colorSpace: space])
    return context.createCGImage(image.cropped(to: crop), from: crop)
  }

  // MARK: Transitions

  /// Keeps the picture as it is. The presenter calls this when a still goes
  /// up over one of the level's windows: until the still is gone, whatever
  /// happens to that window on the level's display is not shown.
  func freeze() {
    lock.lock()
    freezes += 1
    lock.unlock()
  }

  /// Lets the picture move again once every still is gone, starting with the
  /// newest frame. Main thread only.
  func unfreeze() {
    lock.lock()
    freezes = max(0, freezes - 1)
    let thawed = freezes == 0
    // The picture moves again, with whatever list the capture took meanwhile.
    let listChanged = thawed && shownLeftOut != leftOut
    if thawed {
      shownLeftOut = leftOut
      pendingAdoption = nil
      adoptionWork?.cancel()
      adoptionWork = nil
    }
    lock.unlock()
    if thawed { showLatest() }
    if listChanged { onListTaken?() }
  }

  /// Leaves an on-screen rectangle of the live picture blank while a still
  /// covers it, so the new picture never shows around the still. Main thread only.
  func blank(_ rect: CGRect) {
    blanked.append(rect)
    applyBlanks()
  }

  /// Shows the live picture again where ``blank(_:)`` hid it. Main thread only.
  func unblank(_ rect: CGRect) {
    if let index = blanked.firstIndex(of: rect) { blanked.remove(at: index) }
    applyBlanks()
  }

  /// The refusal: the picture moves 4 points aside and back. Main thread only.
  func nudge() {
    let animation = CAKeyframeAnimation(keyPath: "position.x")
    animation.values = [0, Tokens.Size.refusalNudge, 0]
    animation.keyTimes = [0, 0.4, 1]
    animation.isAdditive = true
    animation.duration = Tokens.Motion.refusalNudge
    animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
    live.add(animation, forKey: "nudge")
  }

  private func applyBlanks() {
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    if blanked.isEmpty {
      live.mask = nil
    } else {
      // Everything except the blanked rectangles: the even-odd rule cuts them
      // out. They are joined into one outline first. Two rectangles that
      // overlap would cancel each other where they do, and the picture would
      // show through in the very place both stills cover.
      let holes = blanked.reduce(CGMutablePath() as CGPath) { joined, rect in
        joined.union(CGPath(rect: WindowServer.layerRect(rect, in: geometry.realUsable), transform: nil))
      }
      let path = CGMutablePath()
      path.addRect(live.bounds)
      path.addPath(holes)
      let mask = CAShapeLayer()
      mask.frame = live.bounds
      mask.fillRule = .evenOdd
      mask.path = path
      live.mask = mask
    }
    CATransaction.commit()
  }
}

/// One frame of a capture, kept out of the stream's pool while it is used.
///
/// A stream hands out its frames in a few surfaces that it uses again and
/// again, and it writes the next frame into any surface that nobody uses.
/// "Uses" is the surface's use count, not a reference to it: a surface that
/// is only referenced is written over while it is read, which tears a still
/// and lets a frozen picture move. This object holds one use for as long as
/// it lives. The picture holds at most two (the frame on screen and the
/// newest one) of the stream's three surfaces, so the stream never runs dry.
final class HeldSurface {
  let surface: IOSurfaceRef

  init(_ surface: IOSurfaceRef) {
    self.surface = surface
    IOSurfaceIncrementUseCount(surface)
  }

  deinit {
    IOSurfaceDecrementUseCount(surface)
  }
}
