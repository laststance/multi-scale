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
      DispatchQueue.main.asyncAfter(deadline: .now() + after) { [weak self] in
        guard let self, self.isShown else { return }
        if self.imageSchedule.retryFired(at: ProcessInfo.processInfo.systemUptime) { self.readImage() }
      }
    case .owed:
      break
    }
  }

  /// Reads the system cursor image into the window, unconditionally.
  private func readImage() {
    guard let cursor = NSCursor.currentSystem else { return }
    imageView.image = cursor.image
    hotSpot = cursor.hotSpot
    if window.frame.size != cursor.image.size { window.setContentSize(cursor.image.size) }
  }
}
