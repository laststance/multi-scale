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

  /// The pointer's fill and outline colours of the accessibility settings,
  /// or `nil` when they are the ordinary black and white. Like the size,
  /// the colours are the compositor's own: `NSCursor`'s image is always the
  /// stock black and white, whatever the user sees (issue #10).
  private static func pointerColors() -> (fill: NSColor, outline: NSColor)? {
    func color(_ key: String) -> NSColor? {
      guard
        let dict = CFPreferencesCopyAppValue(key as CFString, "com.apple.universalaccess" as CFString) as? [String: Double]
      else { return nil }
      guard let red = dict["red"] else { return nil }
      guard let green = dict["green"] else { return nil }
      guard let blue = dict["blue"] else { return nil }
      return NSColor(srgbRed: red, green: green, blue: blue, alpha: dict["alpha"] ?? 1)
    }
    guard let fill = color("cursorFill"), let outline = color("cursorOutline") else { return nil }
    return (fill, outline)
  }

  /// The cursor image in the user's pointer colours: the stock image is
  /// black on white with every step between on the anti-aliased edge, so a
  /// pixel's lightness says how much of it is outline — the same blend the
  /// system itself composes. Every representation is recoloured, since the
  /// one drawn is the resolution's choice. The recoloured copy is kept:
  /// the pixels of four resolutions are work no pointer movement should
  /// pay for twice, and the system's images are the same few instances.
  private static var recoloredCache: [Int: NSImage] = [:]

  private static func recolor(_ image: NSImage, fill: NSColor, outline: NSColor) -> NSImage? {
    // The colours are part of the key: a change of them while zoomed is
    // honoured at the next read rather than never.
    var hasher = Hasher()
    hasher.combine(ObjectIdentifier(image))
    hasher.combine(fill.description)
    hasher.combine(outline.description)
    let key = hasher.finalize()
    if let cached = recoloredCache[key] { return cached }
    guard let copy = image.copy() as? NSImage else { return nil }
    guard let f = fill.usingColorSpace(.deviceRGB) else { return nil }
    guard let o = outline.usingColorSpace(.deviceRGB) else { return nil }
    for case let rep as NSBitmapImageRep in copy.representations {
      for y in 0..<rep.pixelsHigh {
        for x in 0..<rep.pixelsWide {
          guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
          let light = 0.299 * pixel.redComponent + 0.587 * pixel.greenComponent + 0.114 * pixel.blueComponent
          let recolored = NSColor(
            srgbRed: f.redComponent * (1 - light) + o.redComponent * light,
            green: f.greenComponent * (1 - light) + o.greenComponent * light,
            blue: f.blueComponent * (1 - light) + o.blueComponent * light,
            alpha: pixel.alphaComponent)
          rep.setColor(recolored, atX: x, y: y)
        }
      }
    }
    if recoloredCache.count > 8 { recoloredCache.removeAll() }
    recoloredCache[key] = copy
    return copy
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

  /// Reads the system cursor image into the window, unconditionally, at the
  /// size the user's pointer is set to. The hot spot grows with the image,
  /// as it does on the system's own cursor.
  private func readImage() {
    guard let cursor = NSCursor.currentSystem else { return }
    let scale = Self.pointerScale()
    var image = cursor.image
    if let colors = Self.pointerColors(), let recolored = Self.recolor(image, fill: colors.fill, outline: colors.outline) {
      image = recolored
    }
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
