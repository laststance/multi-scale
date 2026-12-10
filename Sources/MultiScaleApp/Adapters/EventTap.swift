import AppKit
import Carbon.HIToolbox
import MultiScaleCore

/// Marks the events the tool posts itself, so its own tap lets them through.
private let ownEventMark: Int64 = 0x4D53_5A4D

/// What the event tap reads without asking anyone: the levels as the pointer
/// bridge sees them, and the frontmost app's shortcut state.
///
/// It is prepared ahead of time by the interface and replaced as a whole. The
/// tap's thread only ever takes a lock that is held for a copy (decision R1).
final class BridgeBoard: BridgeFacts {
  private let lock = NSLock()
  private var currentWorld = BridgeWorld()
  private var currentShortcutFacts = ShortcutFacts()
  /// The overlay's window number of each level.
  private var overlays: [LevelKey: Int] = [:]
  /// The windows on each level's display that its picture leaves out.
  private var leftOut: [LevelKey: Set<Int>] = [:]

  var world: BridgeWorld {
    lock.lock()
    defer { lock.unlock() }
    return currentWorld
  }

  var shortcutFacts: ShortcutFacts {
    get {
      lock.lock()
      defer { lock.unlock() }
      return currentShortcutFacts
    }
    set {
      lock.lock()
      currentShortcutFacts = newValue
      lock.unlock()
    }
  }

  /// Replaces the levels and what belongs to them.
  ///
  /// The rectangles that hold clicks are not taken from here: they come
  /// through ``hold(_:)``, at once, and this slower refresh must not put an
  /// older set back.
  func update(world: BridgeWorld, overlays: [LevelKey: Int], leftOut: [LevelKey: Set<Int>]) {
    lock.lock()
    var world = world
    world.covered = currentWorld.covered
    currentWorld = world
    self.overlays = overlays
    self.leftOut = leftOut
    lock.unlock()
  }

  /// Sets the on-screen rectangles in which clicks are held back, right now.
  ///
  /// The engine puts a still over a window and moves the window in the next
  /// moment. The levels are prepared on a queue of their own, a little
  /// later; if the rectangles travelled with them, a click on the still in
  /// between would reach whatever is under it. Called on the engine's queue
  /// with every new state, before the engine goes on.
  func hold(_ covered: [CGRect]) {
    lock.lock()
    currentWorld.covered = covered
    lock.unlock()
  }

  // MARK: BridgeFacts

  func realWindowIsOnTop(at point: CGPoint, of level: LevelKey) -> Bool {
    lock.lock()
    let overlay = overlays[level]
    lock.unlock()
    // The hit test skips click-through windows, the overlays among them.
    let hit = WindowServer.windowNumber(takingClickAt: point)
    guard hit > 0, let overlay else { return false }
    // The same question among the windows below the overlay: a different
    // answer means that the window that takes the click is above the overlay.
    // Two hit tests cost far less than listing every window on screen.
    return hit != WindowServer.windowNumber(takingClickAt: point, below: overlay)
  }

  func recipient(at point: CGPoint, on level: LevelKey) -> BridgeRecipient {
    let hit = WindowServer.windowNumber(takingClickAt: point)
    guard hit > 0 else { return .nothing }
    lock.lock()
    defer { lock.unlock() }
    return leftOut[level]?.contains(hit) == true ? .hidden : .shown
  }
}

/// Turns a key code into the character the keyboard produces.
///
/// The keyboard layout is read on the main thread, where the text input
/// system wants to be asked, and kept; translating a key code with the kept
/// layout needs no system call, so the tap's thread can do it.
final class KeyDecoder {
  private let lock = NSLock()
  private var layout: Data?
  private var keyboardType: UInt32 = 0

  /// Reads the current keyboard layout. Main thread only. Called at the start
  /// and whenever the input source changes.
  func refresh() {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return }
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    lock.lock()
    layout = data
    keyboardType = UInt32(LMGetKbdType())
    lock.unlock()
  }

  /// The character a key produces with or without Shift, ignoring every other modifier.
  ///
  /// - Returns: `nil` when no layout is known or the key produces nothing.
  func character(for keyCode: CGKeyCode, shift: Bool) -> String? {
    lock.lock()
    let data = layout
    let type = keyboardType
    lock.unlock()
    guard let data else { return nil }
    var deadKeys: UInt32 = 0
    var length = 0
    var characters = [UniChar](repeating: 0, count: 4)
    // Only Shift takes part: Command and Control would turn "+" into a control code.
    let modifiers: UInt32 = shift ? UInt32(shiftKey >> 8) & 0xFF : 0
    let status = data.withUnsafeBytes { raw -> OSStatus in
      guard let keyboard = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
      return UCKeyTranslate(
        keyboard, keyCode, UInt16(kUCKeyActionDown), modifiers, type, OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys,
        characters.count, &length, &characters)
    }
    guard status == noErr, length > 0 else { return nil }
    return String(utf16CodeUnits: characters, count: length)
  }
}

/// The event tap: the zoom keys and the pointer bridge.
///
/// It runs on a thread of its own and waits for nobody (decision R1). Keys
/// without Command leave it before they are looked at, and nothing about any
/// key is stored or logged (decision R8). Pointer events go to
/// ``BridgeLogic``, which decides; the tap only carries the decision out.
final class EventTap: PointerPort {
  /// How long a held mouse button may keep a level's display alive (decision R27).
  static let dragLimit: TimeInterval = 5

  let board: BridgeBoard
  let keys = KeyDecoder()

  /// Called on the tap's thread when the tool takes a key. The second value
  /// says whether it was a plain key (Command without Control), the third is
  /// the process the key was going to — the one the judgment spoke of.
  var onCommand: ((ShortcutCommand, Bool, Int32) -> Void)?
  /// Called on the tap's thread when an app keeps Command-plus for itself.
  var onSelfZoomHint: (() -> Void)?
  /// Called on the tap's thread when a plain zoom key (Command without
  /// Control) was pressed, whoever gets it, with the process the key goes
  /// to: the moment to check whether the reading of that app's menus is
  /// still fresh.
  var onPlainZoomKey: ((Int32) -> Void)?
  /// Called on the tap's thread with what to do with the drawn cursor.
  var onCursor: ((BridgeOutput.Cursor) -> Void)?

  private var tap: CFMachPort?
  /// The keys' own tap, at the session's annotated point: every event there
  /// carries the process it is being delivered to, which is what the shortcut
  /// judgment needs. Kept apart from the pointer's tap because the annotation
  /// comes with activation side effects for mouse-downs.
  private var keyTap: CFMachPort?
  private var runLoop: CFRunLoop?
  /// The bridge session. Touched on the tap's thread only.
  private var logic = BridgeLogic()
  /// The key the tool took and that is still held. Touched on the tap's thread only.
  private var held = HeldShortcut()
  private let ready = DispatchSemaphore(value: 0)
  private let startLock = NSLock()
  /// Whether the tap was created. Guarded by `startLock`.
  private var started = false
  /// How long a creation that failed is left alone before it is tried
  /// again: five seconds. The interface asks at every refresh and the engine
  /// before every zoom, and each try starts a thread and waits for it.
  /// Guarded by `startLock`.
  private var creation = PauseAfterFailure(5)
  /// `MULTI_SCALE_TRACE_BRIDGE=1` logs the bridge's decisions, for troubleshooting.
  private let trace = ["1", "2"].contains(ProcessInfo.processInfo.environment["MULTI_SCALE_TRACE_BRIDGE"] ?? "")
  /// `MULTI_SCALE_TRACE_BRIDGE=2` also logs every movement inside a session:
  /// where macOS says the pointer is, the movement it reports, and what the
  /// bridge did. Only real hardware shows what macOS reports after a warp.
  private let traceMovement = ProcessInfo.processInfo.environment["MULTI_SCALE_TRACE_BRIDGE"] == "2"

  init(board: BridgeBoard) {
    self.board = board
  }

  /// Whether macOS currently delivers events to the taps.
  var isEnabled: Bool {
    guard let tap, let keyTap else { return false }
    return CGEvent.tapIsEnabled(tap: tap) && CGEvent.tapIsEnabled(tap: keyTap)
  }

  /// Creates the tap once Accessibility allows it, and only once.
  ///
  /// Never before the grant: creating an event tap without it makes macOS
  /// show its own "would like to control this computer" alert. On a first
  /// run that alert came up over the setup window, before the window had
  /// said what the permission is for. Called by the interface at the start
  /// and after every grant, and by ``isRunning`` when the engine asks: the
  /// engine can be asked for a zoom before the interface has started.
  ///
  /// - Returns: Whether the tap exists now.
  @discardableResult
  func startIfNeeded() -> Bool {
    startLock.lock()
    defer { startLock.unlock() }
    if started { return true }
    guard AXIsProcessTrusted() else { return false }
    switch creation.attempt(now: { ProcessInfo.processInfo.systemUptime }, start) {
    case .tooSoon:
      // A try that failed a moment ago is not repeated at once.
      break
    case .succeeded:
      started = true
    case .failed(let isFirst):
      // Said once for a row of failures, not at every try.
      if isFirst { Log.error("the event tap could not be created although Accessibility is granted") }
    }
    return started
  }

  /// Starts the tap on its own thread.
  ///
  /// - Returns: `false` when macOS refuses the tap, which means Accessibility
  ///   is not granted.
  private func start() -> Bool {
    let thread = Thread { [self] in
      let types: [CGEventType] = [
        .mouseMoved, .leftMouseDown, .leftMouseUp, .leftMouseDragged, .rightMouseDown, .rightMouseUp,
        .rightMouseDragged, .otherMouseDown, .otherMouseUp, .otherMouseDragged,
      ]
      let mask = types.reduce(CGEventMask(0)) { $0 | (CGEventMask(1) << CGEventMask($1.rawValue)) }
      let keyMask = CGEventMask(1) << CGEventMask(CGEventType.keyDown.rawValue)
      let taps = (
        CGEvent.tapCreate(
          tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: mask,
          callback: eventTapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque()),
        CGEvent.tapCreate(
          tap: .cgAnnotatedSessionEventTap, place: .headInsertEventTap, options: .defaultTap, eventsOfInterest: keyMask,
          callback: eventTapCallback, userInfo: Unmanaged.passUnretained(self).toOpaque())
      )
      guard let pointer = taps.0, let keys = taps.1 else {
        ready.signal()
        return
      }
      self.tap = pointer
      keyTap = keys
      runLoop = CFRunLoopGetCurrent()
      for created in [pointer, keys] {
        CFRunLoopAddSource(runLoop, CFMachPortCreateRunLoopSource(kCFAllocatorDefault, created, 0), .commonModes)
        CGEvent.tapEnable(tap: created, enable: true)
      }
      ready.signal()
      CFRunLoopRun()
    }
    thread.name = "io.laststance.multi-scale.tap"
    thread.qualityOfService = .userInteractive
    thread.start()
    ready.wait()
    return tap != nil
  }

  // MARK: PointerPort

  /// Whether the keys and the pointer reach the tool right now.
  ///
  /// Asked by the engine before every zoom. A tap that was never created is
  /// created here when Accessibility allows it, and one that macOS switched
  /// off is switched on again: only a tap that stays off refuses the zoom.
  var isRunning: Bool {
    guard startIfNeeded(), let tap, let keyTap else { return false }
    for created in [tap, keyTap] {
      if !CGEvent.tapIsEnabled(tap: created) { CGEvent.tapEnable(tap: created, enable: true) }
    }
    return CGEvent.tapIsEnabled(tap: tap) && CGEvent.tapIsEnabled(tap: keyTap)
  }

  func leave(level key: LevelKey) {
    guard runLoop != nil else { return }
    // The session belongs to the tap's thread, so the tap's thread is asked.
    if onTapThread({ self.leaveNow(key) }) ?? true { return }
    // A button is held: the level is left at its release, or when the limit is up.
    let deadline = Date().addingTimeInterval(Self.dragLimit)
    while Date() < deadline {
      usleep(50_000)
      if onTapThread({ self.logic.state != .inside(key) }) ?? true { return }
    }
    _ = onTapThread { () -> Bool in
      // Left since the last look: nothing to force.
      guard let forced = self.logic.forceLeave(key, world: self.board.world) else { return true }
      // The app is told that the buttons are up, where it believes the pointer is.
      for button in forced.release { Self.postRelease(of: button, at: forced.at) }
      self.apply(forced.output, to: nil)
      return true
    }
  }

  /// Leaves a level now, unless a button is held.
  ///
  /// - Returns: Whether the level is left.
  private func leaveNow(_ key: LevelKey) -> Bool {
    guard let output = logic.leave(key, world: board.world) else { return false }
    apply(output, to: nil)
    return true
  }

  /// Runs work on the tap's thread and waits for it, for at most a second.
  private func onTapThread<T>(_ work: @escaping () -> T) -> T? {
    guard let runLoop else { return nil }
    let done = DispatchSemaphore(value: 0)
    var result: T?
    CFRunLoopPerformBlock(runLoop, CFRunLoopMode.commonModes.rawValue) {
      result = work()
      done.signal()
    }
    CFRunLoopWakeUp(runLoop)
    return done.wait(timeout: .now() + 1) == .success ? result : nil
  }

  private static func postRelease(of button: Int, at point: CGPoint) {
    let type: CGEventType = button == 0 ? .leftMouseUp : (button == 1 ? .rightMouseUp : .otherMouseUp)
    let mouseButton = CGMouseButton(rawValue: UInt32(button)) ?? .left
    guard let event = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: point, mouseButton: mouseButton) else { return }
    event.setIntegerValueField(.eventSourceUserData, value: ownEventMark)
    event.post(tap: .cgSessionEventTap)
  }

  // MARK: Events (the tap's thread)

  /// Handles one event.
  ///
  /// - Returns: The event to deliver, or `nil` to swallow it.
  fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
    let pass = Unmanaged.passUnretained(event)
    switch type {
    case .tapDisabledByTimeout, .tapDisabledByUserInput:
      // macOS switched a tap off; without them zoomed windows cannot be reached.
      for created in [tap, keyTap].compactMap({ $0 }) { CGEvent.tapEnable(tap: created, enable: true) }
      // Events were missed meanwhile, a button's release perhaps among them:
      // the held buttons are read from the system again.
      if let output = logic.resync(heldButtons: Self.heldButtons(), world: board.world) { apply(output, to: nil) }
      return pass
    case .keyDown:
      return takes(key: event) ? nil : pass
    default:
      // The tool's own events are not bridged a second time.
      guard event.getIntegerValueField(.eventSourceUserData) != ownEventMark, let pointer = Self.bridgeEvent(type, event) else {
        return pass
      }
      return swallows(pointer, event) ? nil : pass
    }
  }

  /// Decides about a key press.
  ///
  /// - Returns: Whether the tool takes the key.
  private func takes(key event: CGEvent) -> Bool {
    let flags = event.flags
    // A key without Command is not looked at (decision R8).
    guard flags.contains(.maskCommand) else { return false }
    let code = CGKeyCode(event.getIntegerValueField(.keyboardEventKeycode))
    guard let character = keys.character(for: code, shift: flags.contains(.maskShift)) else { return false }
    let stroke = KeyStroke(
      character: character, command: true, control: flags.contains(.maskControl), option: flags.contains(.maskAlternate),
      isRepeat: event.getIntegerValueField(.keyboardEventAutorepeat) != 0, physicalKey: Int(code))
    // The process the window server is delivering the key to. The tap is at
    // the session's annotated point, where every event carries its target, so
    // the judgment below speaks of the app the key is for — never of the app
    // a notification said was in front a few milliseconds ago, however app
    // switches race. The command that follows is pinned to the same process.
    let target = Int32(event.getIntegerValueField(.eventTargetUnixProcessID))
    guard target > 0 else { return false }
    // Only a plain zoom key, whoever owns it: any other Command key is no
    // reason to read the app's menus again.
    if ShortcutPolicy.isPlainZoomKey(stroke), !stroke.isRepeat { onPlainZoomKey?(target) }
    let context = board.shortcutFacts.context(targeting: target, selfPID: getpid())
    switch held.resolve(stroke, ruled: ShortcutPolicy.decide(stroke, context: context)) {
    case .pass:
      return false
    case .passWithHint:
      onSelfZoomHint?()
      return false
    case .take(let command):
      onCommand?(command, !stroke.control, target)
      return true
    case .swallow:
      return true
    }
  }

  /// Feeds a pointer event to the bridge and carries out what it decides.
  ///
  /// - Returns: Whether the event is swallowed.
  private func swallows(_ pointer: BridgeEvent, _ event: CGEvent) -> Bool {
    let world = board.world
    // Nothing is zoomed, none of the tool's displays exists and no session is
    // open: movement is not the tool's business.
    if case .moved = pointer, world.levels.isEmpty, world.fences.isEmpty, logic.state == .outside { return false }
    let before = logic.state
    let started = ProcessInfo.processInfo.systemUptime
    let output = logic.handle(pointer, world: world, facts: board)
    let took = ProcessInfo.processInfo.systemUptime - started
    apply(output, to: event)
    if trace {
      // A decision that took long kept the event, and every event behind it, waiting.
      if took > 0.02 { Log.info("bridge: a decision took \(Int(took * 1000)) ms") }
      traceLine(pointer, before: before, output: output, world: world)
      if traceMovement, case .moved(let location, let delta, let time) = pointer, before != .outside || logic.state != .outside {
        let point = { (p: CGPoint?) in p.map { String(format: "(%.1f,%.1f)", $0.x, $0.y) } ?? "no" }
        Log.info(
          "bridge: t \(Int(time * 1000)) at \(point(location)) delta \(String(format: "(%.1f,%.1f)", delta.dx, delta.dy)) warp \(point(output.warp)) rewritten \(point(output.location))"
        )
      }
    }
    return output.swallow
  }

  /// One line per mouse-down and per change of the session, when
  /// `MULTI_SCALE_TRACE_BRIDGE=1`. It answers "why did my click not reach
  /// the zoomed window". Coordinates are logged only with this switch on.
  private func traceLine(_ pointer: BridgeEvent, before: BridgeLogic.State, output: BridgeOutput, world: BridgeWorld) {
    var isDown = false
    var location = CGPoint.zero
    switch pointer {
    case .down(_, let point, _):
      isDown = true
      location = point
    case .moved(let point, _, _), .up(_, let point, _):
      location = point
    }
    guard isDown || before != logic.state else { return }
    let hit = WindowServer.windowNumber(takingClickAt: location)
    let levels = world.levels.map { "\($0.key.percent)%:\($0.contentFrames.count) windows" }.joined(separator: ", ")
    Log.info(
      "bridge: \(isDown ? "down" : "move") at (\(Int(location.x)),\(Int(location.y))) \(before) -> \(logic.state); window under it \(hit); levels [\(levels)]; warp \(output.warp.map { "(\(Int($0.x)),\(Int($0.y)))" } ?? "no"), swallow \(output.swallow)"
    )
  }

  private func apply(_ output: BridgeOutput, to event: CGEvent?) {
    if let warp = output.warp {
      CGWarpMouseCursorPosition(warp)
      // Without this, macOS holds pointer movement back for a moment after a warp.
      CGAssociateMouseAndMouseCursorPosition(1)
    }
    if let location = output.location { event?.location = location }
    if let cursor = output.cursor { onCursor?(cursor) }
  }

  /// The mouse buttons the system says are held, by the numbers the bridge uses.
  private static func heldButtons() -> Set<Int> {
    var held: Set<Int> = []
    // Left, right, and the other buttons a mouse can have.
    for number in 0..<8 {
      guard let button = CGMouseButton(rawValue: UInt32(number)) else { continue }
      if CGEventSource.buttonState(.combinedSessionState, button: button) { held.insert(number) }
    }
    return held
  }

  private static func bridgeEvent(_ type: CGEventType, _ event: CGEvent) -> BridgeEvent? {
    let location = event.location
    // The timestamp counts nanoseconds.
    let time = TimeInterval(event.timestamp) / 1_000_000_000
    switch type {
    case .mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged:
      let delta = CGVector(dx: event.getDoubleValueField(.mouseEventDeltaX), dy: event.getDoubleValueField(.mouseEventDeltaY))
      return .moved(location: location, delta: delta, time: time)
    case .leftMouseDown: return .down(button: 0, location: location, time: time)
    case .rightMouseDown: return .down(button: 1, location: location, time: time)
    case .otherMouseDown:
      return .down(button: Int(event.getIntegerValueField(.mouseEventButtonNumber)), location: location, time: time)
    case .leftMouseUp: return .up(button: 0, location: location, time: time)
    case .rightMouseUp: return .up(button: 1, location: location, time: time)
    case .otherMouseUp:
      return .up(button: Int(event.getIntegerValueField(.mouseEventButtonNumber)), location: location, time: time)
    default: return nil
    }
  }
}

/// The C callback of the tap. It only finds the ``EventTap`` and hands over.
private func eventTapCallback(
  proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
  guard let userInfo else { return Unmanaged.passUnretained(event) }
  return Unmanaged<EventTap>.fromOpaque(userInfo).takeUnretainedValue().handle(type, event)
}
