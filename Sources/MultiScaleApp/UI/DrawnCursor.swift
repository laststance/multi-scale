import AppKit
import MultiScaleCore

/// The cursor the tool draws while the real pointer is on a virtual display.
///
/// Inside the pointer bridge the system draws the cursor where nobody can see
/// it, so the tool shows the current system cursor image over the picture, at
/// its normal size and with its hot spot on the mapped point. There is never
/// a second cursor: the system's is on the virtual display.
final class DrawnCursor {
  /// The cursor image is read again at most this often while it is shown.
  private static let imageInterval: TimeInterval = 1.0 / 30

  private let window: NSWindow
  private let imageView = NSImageView()
  private var hotSpot = CGPoint.zero
  private var lastImageRead: TimeInterval = 0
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
  /// arrow at a window's edge.
  private func refreshImage() {
    let now = ProcessInfo.processInfo.systemUptime
    guard now - lastImageRead >= Self.imageInterval || imageView.image == nil else { return }
    lastImageRead = now
    guard let cursor = NSCursor.currentSystem else { return }
    imageView.image = cursor.image
    hotSpot = cursor.hotSpot
    if window.frame.size != cursor.image.size { window.setContentSize(cursor.image.size) }
  }
}
