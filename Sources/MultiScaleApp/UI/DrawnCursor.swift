import AppKit
import MultiScaleCore

/// The cursor the tool draws while the real pointer is on a virtual display.
///
/// Inside the pointer bridge the system draws the cursor where nobody can see
/// it, so the tool shows the current system cursor image over the picture, at
/// its normal size and with its hot spot on the mapped point. There is never
/// a second cursor: the system's is on the virtual display.
final class DrawnCursor {
  private let window: NSWindow
  private let imageView = NSImageView()
  private var hotSpot = CGPoint.zero
  /// When the image was read and which retry is owed, as a pure decision.
  private var imageSchedule = CursorImageSchedule()
  private var isShown = false

  /// Creates the cursor's window. Main thread only, like every other member.
  init() {
    window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 32, height: 32), styleMask: .borderless, backing: .buffered, defer: false)
    window.isOpaque = false
    window.backgroundColor = .clear
    window.hasShadow = false
    window.ignoresMouseEvents = true
    window.isReleasedWhenClosed = false
    window.animationBehavior = .none
    // Above everything, as the system's cursor is.
    window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
    window.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle, .fullScreenAuxiliary]
    imageView.imageScaling = .scaleNone
    imageView.imageAlignment = .alignBottomLeft
    window.contentView = imageView
  }

  /// Carries out what the pointer bridge decided.
  func apply(_ cursor: BridgeOutput.Cursor) {
    switch cursor {
    case .hidden:
      guard isShown else { return }
      isShown = false
      window.orderOut(nil)
    case .shown(_, let point):
      refreshImage()
      // Without an image there is nothing to show yet: an empty window in
      // the pointer's place would be worse than none. The next update asks
      // for the image again.
      guard imageView.image != nil else { return }
      // The hot spot is measured from the image's top-left corner.
      let size = window.frame.size
      window.setFrameOrigin(NSPoint(x: point.x - hotSpot.x, y: WindowServer.primaryHeight - (point.y - hotSpot.y) - size.height))
      if !isShown {
        isShown = true
        window.orderFrontRegardless()
      }
    }
  }

  /// The user's pointer size from the accessibility settings, with 1 as the
  /// ordinary size. The system's own cursor grows with it everywhere on the
  /// Mac; `NSCursor`'s image does not, so a cursor drawn without it would
  /// shrink inside a zoomed window (issue #10).
  private static func pointerScale() -> CGFloat {
    guard let size = CFPreferencesCopyAppValue("mouseDriverCursorSize" as CFString, "com.apple.universalaccess" as CFString) as? Double
    else { return 1 }
    // A size under one is not offered, and a number out of reach is no
    // setting's business: clamped to what the slider can say.
    return min(max(CGFloat(size), 1), 4)
  }

  /// Takes the system's current cursor image: an I-beam over text, a resize
  /// arrow at a window's edge. A read the throttle turns down is owed: the
  /// cursor can change with the last movement of a series, and no later event
  /// would ever ask — so one retry is scheduled, and the image is never stale
  /// beyond the interval.
  private func refreshImage() {
    let now = ProcessInfo.processInfo.systemUptime
    if imageView.image == nil {
      // Without an image there is no throttle: the first read must happen now.
      imageSchedule = CursorImageSchedule(lastRead: -.infinity)
    }
    switch imageSchedule.wantRead(at: now) {
    case .read:
      readImage()
    case .retry(let after):
      armRetry(after: after)
    case .owed:
      break
    }
  }

  /// Arms the one retry of an owed read. When it fires, what the schedule
  /// answers decides: a read still owed before its time is armed again, so
  /// no owed read is ever lost to a fire that rounding landed a hair early.
  private func armRetry(after seconds: TimeInterval) {
    DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [weak self] in
      guard let self, self.isShown else { return }
      switch self.imageSchedule.retryFired(at: ProcessInfo.processInfo.systemUptime) {
      case .read:
        self.readImage()
      case .rearm(let again):
        self.armRetry(after: again)
      case .moot:
        break
      }
    }
  }

  /// Reads the system cursor image into the window, unconditionally, at the
  /// size the user's pointer is set to. The hot spot grows with the image,
  /// as it does on the system's own cursor. The colours need no work of the
  /// tool's own: the system bakes the accessibility fill and outline into
  /// the image it hands over — verified in the machine, where an orange
  /// pointer's `NSCursor` image is an orange arrow (issue #10).
  private func readImage() {
    guard let cursor = NSCursor.currentSystem else { return }
    let scale = Self.pointerScale()
    var image = cursor.image
    var hot = cursor.hotSpot
    if scale != 1, let copy = image.copy() as? NSImage {
      copy.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
      image = copy
      hot = CGPoint(x: hot.x * scale, y: hot.y * scale)
    }
    imageView.image = image
    hotSpot = hot
    if window.frame.size != image.size { window.setContentSize(image.size) }
  }
}
