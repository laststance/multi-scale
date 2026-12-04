// multi-scale-gates: live checks of the product on this Mac, with the fixture app.
//
//   multi-scale-gates [steps] [keys] [bridge] [crash] [hang] [demo]
//
// Without arguments it runs all six. Every gate starts
// its own agent in an isolated state folder, touches only the fixture app,
// and puts the pointer back where it found it. The pointer is never sent
// near a screen corner, because corners can have actions.
//
// The gates need the same two permissions as the tool, plus Accessibility for
// posting input. A development build runs under the terminal's grants.

import AppKit
import ApplicationServices
import Carbon.HIToolbox

setlinebuf(stdout)

// MARK: Small tools

/// Pauses for a number of seconds.
func nap(_ seconds: TimeInterval) {
  usleep(useconds_t(seconds * 1_000_000))
}

/// Waits until a condition holds.
///
/// - Returns: Whether it held within the limit.
@discardableResult
func wait(upTo limit: TimeInterval, until condition: () -> Bool) -> Bool {
  let deadline = Date().addingTimeInterval(limit)
  while Date() < deadline {
    if condition() { return true }
    nap(0.02)
  }
  return condition()
}

/// A failed check, with what was seen.
struct GateFailure: Error {
  let message: String
}

/// Throws unless a check holds.
func expect(_ condition: Bool, _ message: @autoclosure () -> String) throws {
  if !condition { throw GateFailure(message: message()) }
}

// MARK: The fixture

/// One fixture process and what it logged.
final class Fixture {
  let process = Process()
  let logURL: URL
  var pid: Int32 { process.processIdentifier }

  init(binary: URL, home: URL, name: String, frame: CGRect, extra: [String] = []) throws {
    logURL = home.appendingPathComponent("\(name).log")
    process.executableURL = binary
    process.arguments =
      [
        "--log", logURL.path, "--title", "fixture \(name)", "--frame",
        "\(Int(frame.minX)),\(Int(frame.minY)),\(Int(frame.width)),\(Int(frame.height))",
      ] + extra
    try process.run()
    guard wait(upTo: 5, until: { self.lines().contains { $0.contains(" WINDOW ") } }) else {
      // The harness never learns of a fixture whose start failed, so it is ended here.
      process.terminate()
      throw GateFailure(message: "the fixture did not open its window within 5 seconds")
    }
    nap(0.3)
  }

  func lines() -> [String] {
    ((try? String(contentsOf: logURL, encoding: .utf8)) ?? "").split(separator: "\n").map(String.init)
  }

  /// How many lines carry a marker such as " CLICK ".
  func count(_ marker: String) -> Int {
    lines().filter { $0.contains(marker) }.count
  }

  /// The window's frame as the fixture last logged it, in global coordinates.
  func frame() -> CGRect? {
    guard let line = lines().last(where: { $0.contains(" FRAME ") }) else { return nil }
    func value(_ key: String) -> CGFloat? {
      guard let range = line.range(of: " \(key)=") else { return nil }
      return Double(line[range.upperBound...].prefix { $0 != " " }).map { CGFloat($0) }
    }
    guard let x = value("x"), let y = value("y"), let width = value("w"), let height = value("h") else { return nil }
    return CGRect(x: x, y: y, width: width, height: height)
  }

  /// The text field's content as last logged.
  func text() -> String? {
    guard let line = lines().last(where: { $0.contains(" TEXT ") }), let range = line.range(of: " value=") else { return nil }
    return String(line[range.upperBound...])
  }

  func stop() {
    if process.isRunning { process.terminate() }
  }
}

// MARK: The harness

/// Starts the agent and the fixtures in an isolated state folder and cleans up after a gate.
final class Harness {
  let home: URL
  let binaries: URL
  private(set) var agent: Process?
  private(set) var fixtures: [Fixture] = []
  /// The fixture's bundle id: a program without a bundle is named after its executable.
  static let fixtureID = "unbundled.multi-scale-fixture"

  /// - Parameter gate: The gate's name. Each gate gets a state folder of its
  ///   own, so a keeper that has not ended yet can never meet the next gate.
  init(gate: String) throws {
    binaries = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().deletingLastPathComponent()
    home = URL(fileURLWithPath: "/tmp/multi-scale-gates-\(getpid())-\(gate)")
    try? FileManager.default.removeItem(at: home)
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
  }

  /// Whether the agent opens its setup window, as on a first run. Only the
  /// demo gate wants it.
  private var showsSetup = false

  private var environment: [String: String] {
    var environment = ProcessInfo.processInfo.environment
    environment["MULTI_SCALE_HOME"] = home.path
    // No setup window, and the keys act only in the fixture: nothing else on this Mac is touched.
    environment["MULTI_SCALE_NO_SETUP"] = showsSetup ? nil : "1"
    environment["MULTI_SCALE_ONLY"] = Self.fixtureID
    // The bridge's decisions go to the log, so a failed gate can say why.
    environment["MULTI_SCALE_TRACE_BRIDGE"] = "1"
    return environment
  }

  /// - Parameter setup: Whether the agent opens its setup window, as on a first run.
  func startAgent(setup: Bool = false) throws {
    showsSetup = setup
    let process = Process()
    process.executableURL = binaries.appendingPathComponent("multi-scale")
    process.arguments = ["agent", "--foreground"]
    process.environment = environment
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    try process.run()
    agent = process
    guard wait(upTo: 5, until: { self.cli(["status"]).code == 0 }) else {
      throw GateFailure(message: "the agent did not answer `status` within 5 seconds")
    }
  }

  func startFixture(_ name: String, frame: CGRect, extra: [String] = []) throws -> Fixture {
    let fixture = try Fixture(binary: binaries.appendingPathComponent("multi-scale-fixture"), home: home, name: name, frame: frame, extra: extra)
    fixtures.append(fixture)
    return fixture
  }

  /// Runs the command line client against this harness's agent.
  ///
  /// A refusal because the displays are changing (MS3003) is tried again as
  /// the error itself asks: a display the step before made can still be
  /// settling when the next one starts, and the settle is a moment, not a
  /// state. Four more tries two seconds apart cover the slowest settle seen
  /// in a virtual machine that has just woken; a refusal that outlives them
  /// is a real one and fails the gate as before.
  @discardableResult
  func cli(_ arguments: [String]) -> (code: Int32, output: String) {
    var result = run(arguments)
    var tries = 0
    while result.code != 0 && result.output.contains("MS3003") && tries < 4 {
      tries += 1
      Thread.sleep(forTimeInterval: 2)
      result = run(arguments)
    }
    return result
  }

  private func run(_ arguments: [String]) -> (code: Int32, output: String) {
    let process = Process()
    process.executableURL = binaries.appendingPathComponent("multi-scale")
    process.arguments = arguments
    process.environment = environment
    let pipe = Pipe()
    process.standardOutput = pipe
    process.standardError = pipe
    guard (try? process.run()) != nil else { return (-1, "") }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return (process.terminationStatus, String(data: data, encoding: .utf8) ?? "")
  }

  /// Keeps the logs of a failed gate where they can be read afterwards.
  func keepLogs() -> String {
    let kept = "/tmp/multi-scale-gates-last"
    try? FileManager.default.removeItem(atPath: kept)
    try? FileManager.default.createDirectory(atPath: kept, withIntermediateDirectories: true)
    // Only the files: the folder also holds sockets, which cannot be copied.
    for name in (try? FileManager.default.contentsOfDirectory(atPath: home.path)) ?? []
    where name.hasSuffix(".log") || name == "logs" || name.hasSuffix(".json") {
      try? FileManager.default.copyItem(atPath: home.appendingPathComponent(name).path, toPath: "\(kept)/\(name)")
    }
    return kept
  }

  func agentLog() -> String {
    (try? String(contentsOf: home.appendingPathComponent("logs/agent.log"), encoding: .utf8)) ?? ""
  }

  /// What the keeper of this harness's state folder has written.
  func keeperLog() -> String {
    (try? String(contentsOf: home.appendingPathComponent("logs/keeper.log"), encoding: .utf8)) ?? ""
  }

  /// Puts every window back, ends the agent, the keeper and the fixtures.
  func tearDown() {
    if let agent, agent.isRunning {
      cli(["quit"])
      if !wait(upTo: 5, until: { !agent.isRunning }) { agent.terminate() }
    }
    for fixture in fixtures { fixture.stop() }
    fixtures = []
    agent = nil
    // The keeper ends by itself a few seconds after it holds no display. The
    // state folder goes only after the keeper has: its socket lives there.
    if wait(upTo: 12, until: { self.keeperHasEnded() }) {
      try? FileManager.default.removeItem(at: home)
    } else {
      print("        the keeper is still running; its state folder is kept at \(home.path)")
    }
  }

  /// Whether this gate's keeper has ended: nobody holds the lock in this
  /// gate's state folder.
  ///
  /// A keeper is looked for by its lock, not by its command line: a keeper of
  /// somebody else's from the same build folder (a developer's own
  /// `make run`) holds another lock and must not count.
  private func keeperHasEnded() -> Bool {
    let descriptor = open(home.appendingPathComponent("keeper.lock").path, O_RDWR | O_CLOEXEC)
    // No lock file: no keeper was ever started here. Any other failure says
    // nothing about the keeper, and "could not look" is not "ended": the
    // folder with its socket would be removed under a keeper that runs.
    guard descriptor >= 0 else { return errno == ENOENT }
    defer { close(descriptor) }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { return false }
    flock(descriptor, LOCK_UN)
    return true
  }

  /// Whether a process whose command line matches a pattern runs.
  ///
  /// "Could not find out" counts as running: the gates wait for a process to
  /// be gone, and a look that failed must not read as "gone".
  static func isRunning(_ pattern: String) -> Bool {
    let check = Process()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    check.arguments = ["-f", pattern]
    check.standardOutput = FileHandle.nullDevice
    guard (try? check.run()) != nil else { return true }
    check.waitUntilExit()
    // pgrep: 0 a process matched, 1 none did, anything else an error.
    return check.terminationStatus != 1
  }

  /// The process numbers whose command lines match a pattern.
  static func pids(matching pattern: String) -> [pid_t] {
    let check = Process()
    let pipe = Pipe()
    check.executableURL = URL(fileURLWithPath: "/usr/bin/pgrep")
    check.arguments = ["-f", pattern]
    check.standardOutput = pipe
    guard (try? check.run()) != nil else { return [] }
    check.waitUntilExit()
    let text = String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    return text.split(whereSeparator: \.isNewline).compactMap { pid_t($0) }
  }
}

// MARK: Input, as hardware would send it

/// Posts pointer and key events the way a mouse and a keyboard do.
///
/// Movement is relative, with deltas, because that is what the pointer bridge
/// works from; a click is sent wherever the system's pointer is at that moment.
final class Input {
  private let source = CGEventSource(stateID: .hidSystemState)
  /// Where the cursor is on screen, as a user would see it.
  private(set) var onScreen: CGPoint
  let start: CGPoint

  init() {
    start = CGEvent(source: nil)?.location ?? .zero
    onScreen = start
    // Whatever an earlier run left held down is let go of first: a click
    // with Option held hides the app that was in front.
    releaseModifiers()
  }

  /// The modifier keys a gate presses: Control, Option, Command, Shift.
  private static let modifierKeys: [(code: CGKeyCode, flag: CGEventFlags)] = [
    (59, .maskControl), (58, .maskAlternate), (55, .maskCommand), (56, .maskShift),
  ]

  /// Posts one key event with the modifiers that are down at that moment.
  private func post(_ code: CGKeyCode, down: Bool, flags: CGEventFlags) {
    let event = CGEvent(keyboardEventSource: source, virtualKey: code, keyDown: down)
    event?.flags = flags
    event?.post(tap: .cghidEventTap)
  }

  /// Lets go of every modifier key, whether this gate pressed it or not.
  ///
  /// macOS keeps the modifiers of the last posted key event as "held down"
  /// until an event says otherwise: the keys count as down for every click
  /// and key that follows, in this process and in any other, for as long as
  /// nobody touches a real modifier key. A gate that ended on Command-0
  /// left Command held, and every click after it was a Command-click.
  func releaseModifiers() {
    for modifier in Self.modifierKeys {
      post(modifier.code, down: false, flags: [])
      nap(0.005)
    }
  }

  private var pointer: CGPoint { CGEvent(source: nil)?.location ?? .zero }

  /// Moves the cursor to a point on screen in small steps.
  /// Says where the cursor is on screen while the pointer is on a level's
  /// display. Set by a gate that knows its fixtures' pictures.
  var locate: ((CGPoint) -> CGPoint?)?

  func move(to target: CGPoint, steps: Int = 24) {
    slide(to: target, steps: steps)
    // Posted events carry absolute places, which hardware does not; the last
    // points are corrected from where the cursor really is.
    for _ in 0..<4 {
      resync()
      guard abs(target.x - onScreen.x) > 1 || abs(target.y - onScreen.y) > 1 else { break }
      slide(to: target, steps: 3)
    }
    onScreen = target
  }

  /// Reads where the cursor is on screen: on the real display it is where
  /// the pointer is, on a level's display where the picture shows it.
  private func resync() {
    let here = pointer
    if mainBounds.contains(here) { onScreen = here } else if let seen = locate?(here) { onScreen = seen }
  }

  private func slide(to target: CGPoint, steps: Int) {
    resync()
    let total = CGVector(dx: target.x - onScreen.x, dy: target.y - onScreen.y)
    for _ in 0..<steps {
      let delta = CGVector(dx: total.dx / CGFloat(steps), dy: total.dy / CGFloat(steps))
      let here = pointer
      guard
        let event = CGEvent(
          mouseEventSource: source, mouseType: .mouseMoved, mouseCursorPosition: CGPoint(x: here.x + delta.dx, y: here.y + delta.dy),
          mouseButton: .left)
      else { continue }
      event.setDoubleValueField(.mouseEventDeltaX, value: Double(delta.dx))
      event.setDoubleValueField(.mouseEventDeltaY, value: Double(delta.dy))
      event.post(tap: .cghidEventTap)
      nap(0.012)
    }
    nap(0.08)
  }

  /// Presses and releases the left button where the pointer is, when that
  /// place is allowed.
  ///
  /// The place is read once: it is the one that is asked about, and the one
  /// the press and the release carry. Read again for each of them, the
  /// pointer could have left the fixture's level in between, and the click
  /// would land in whatever is there.
  ///
  /// - Parameter allowed: Whether a click may be sent at a place.
  /// - Returns: Whether the click was sent.
  @discardableResult
  func click(where allowed: (CGPoint) -> Bool = { _ in true }) -> Bool {
    let place = pointer
    guard allowed(place) else { return false }
    for type in [CGEventType.leftMouseDown, .leftMouseUp] {
      CGEvent(mouseEventSource: source, mouseType: type, mouseCursorPosition: place, mouseButton: .left)?.post(tap: .cghidEventTap)
      nap(0.04)
    }
    nap(0.12)
    return true
  }

  /// Types text into whatever has the keyboard, key by key.
  ///
  /// Each character is sent as the key that produces it on the current
  /// layout, as a keyboard does. An event that only carries the character,
  /// without its key, is not typed everywhere (measured in a macOS 26
  /// virtual machine).
  ///
  /// - Parameter isInFront: Asked before every key. When it says no, the
  ///   rest is not typed: it would land in whatever app took the keyboard.
  /// - Returns: Whether every character was typed.
  @discardableResult
  func type(_ text: String, whileInFront isInFront: () -> Bool = { true }) -> Bool {
    for character in text {
      guard isInFront() else { return false }
      guard let key = Key.producing(String(character)) else { continue }
      // Shift goes down before a character that needs it and up after it,
      // as on a keyboard, so that it is not left held.
      if key.shift { post(56, down: true, flags: .maskShift) }
      for down in [true, false] {
        post(key.code, down: down, flags: key.shift ? .maskShift : [])
        nap(0.01)
      }
      if key.shift { post(56, down: false, flags: []) }
      nap(0.03)
    }
    nap(0.2)
    return true
  }

  /// Presses a key with modifiers, as a keyboard does: the modifiers go
  /// down one after the other, the key is pressed and released, and the
  /// modifiers go up again.
  ///
  /// A key event that only carries its modifiers as flags, with no event
  /// for the modifier keys themselves, leaves them held down afterwards
  /// (see ``releaseModifiers()``).
  func press(_ key: Key, command: Bool = true, control: Bool = false, option: Bool = false) {
    var wanted: CGEventFlags = []
    if command { wanted.insert(.maskCommand) }
    if control { wanted.insert(.maskControl) }
    if option { wanted.insert(.maskAlternate) }
    if key.shift { wanted.insert(.maskShift) }
    let held = Self.modifierKeys.filter { wanted.contains($0.flag) }
    var flags: CGEventFlags = []
    for modifier in held {
      flags.insert(modifier.flag)
      post(modifier.code, down: true, flags: flags)
      nap(0.005)
    }
    for down in [true, false] {
      post(key.code, down: down, flags: flags)
      nap(0.02)
    }
    for modifier in held.reversed() {
      flags.remove(modifier.flag)
      post(modifier.code, down: false, flags: flags)
      nap(0.005)
    }
  }

  /// Puts the pointer back where the gate found it, and leaves no modifier
  /// key held.
  func restore() {
    releaseModifiers()
    CGWarpMouseCursorPosition(start)
    CGAssociateMouseAndMouseCursorPosition(1)
  }
}

/// A key on the current keyboard layout.
struct Key {
  let code: CGKeyCode
  let shift: Bool

  /// Finds the key that produces a character under the current layout, so the
  /// gate presses the right key on US and JIS keyboards alike.
  static func producing(_ wanted: String) -> Key? {
    guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
      let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
    else { return nil }
    let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
    // Without Shift first: the plain key is what a user would press.
    for shift in [false, true] {
      for code in CGKeyCode(0)..<CGKeyCode(128) {
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
          guard let keyboard = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
          return UCKeyTranslate(
            keyboard, code, UInt16(kUCKeyActionDown), shift ? UInt32(shiftKey >> 8) & 0xFF : 0, UInt32(LMGetKbdType()),
            OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters)
        }
        if status == noErr, length > 0, String(utf16CodeUnits: characters, count: length) == wanted { return Key(code: code, shift: shift) }
      }
    }
    return nil
  }
}

// MARK: Accessibility

/// Finds controls of the fixture and says where they are.
enum Controls {
  static func frame(of element: AXUIElement) -> CGRect? {
    var position: CFTypeRef?
    var size: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
      AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success
    else { return nil }
    var point = CGPoint.zero
    var extent = CGSize.zero
    // The casts cannot fail: both attributes hold values of this type.
    AXValueGetValue(position as! AXValue, .cgPoint, &point)
    AXValueGetValue(size as! AXValue, .cgSize, &extent)
    return CGRect(origin: point, size: extent)
  }

  /// Finds a control by its role and, when given, its title or its placeholder.
  ///
  /// The fixture's text field is told from its labels by its placeholder:
  /// a label that wraps can carry the text field role too.
  static func find(_ root: AXUIElement, role: String, title: String? = nil, placeholder: String? = nil, depth: Int = 8) -> AXUIElement? {
    guard depth >= 0 else { return nil }
    func text(_ attribute: String) -> String? {
      var value: CFTypeRef?
      AXUIElementCopyAttributeValue(root, attribute as CFString, &value)
      return value as? String
    }
    // AppKit names a button in its title, SwiftUI in its description.
    let named = title == nil || text(kAXTitleAttribute as String) == title || text(kAXDescriptionAttribute as String) == title
    if text(kAXRoleAttribute as String) == role, named, placeholder == nil || text(kAXPlaceholderValueAttribute as String) == placeholder {
      return root
    }
    var children: CFTypeRef?
    AXUIElementCopyAttributeValue(root, kAXChildrenAttribute as CFString, &children)
    for child in (children as? [AXUIElement]) ?? [] {
      if let match = find(child, role: role, title: title, placeholder: placeholder, depth: depth - 1) { return match }
    }
    return nil
  }

  /// The frame of an app's first window, where the app itself believes it is.
  static func windowFrame(pid: Int32) -> CGRect? {
    let app = AXUIElementCreateApplication(pid)
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
    return (windows as? [AXUIElement])?.first.flatMap(frame(of:))
  }

  /// An app's windows, as the app itself lists them: title, frame and element.
  static func windows(pid: Int32) -> [(title: String, frame: CGRect, element: AXUIElement)] {
    let app = AXUIElementCreateApplication(pid)
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    return ((value as? [AXUIElement]) ?? []).compactMap { element in
      guard let frame = frame(of: element) else { return nil }
      var title: CFTypeRef?
      AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &title)
      return (title as? String ?? "", frame, element)
    }
  }

  /// A button of an app by its title, wherever it is: in a window, in a
  /// popover, or in the app's menu bar item.
  static func button(pid: Int32, title: String) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    var roots = windows(pid: pid).map(\.element)
    var focused: CFTypeRef?
    if AXUIElementCopyAttributeValue(app, kAXFocusedWindowAttribute as CFString, &focused) == .success, let focused,
      CFGetTypeID(focused) == AXUIElementGetTypeID()
    {
      roots.append(focused as! AXUIElement)
    }
    roots.append(app)
    for root in roots {
      if let match = find(root, role: "AXButton", title: title, depth: 14) { return match }
    }
    return nil
  }

  /// An app's item in the menu bar, as the keyboard and VoiceOver reach it.
  static func menuBarItem(pid: Int32) -> AXUIElement? {
    let app = AXUIElementCreateApplication(pid)
    var bar: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, "AXExtrasMenuBar" as CFString, &bar) == .success, let bar,
      CFGetTypeID(bar) == AXUIElementGetTypeID()
    else { return nil }
    var children: CFTypeRef?
    AXUIElementCopyAttributeValue(bar as! AXUIElement, kAXChildrenAttribute as CFString, &children)
    return (children as? [AXUIElement])?.first
  }

  /// Presses a control the way the keyboard and VoiceOver do.
  @discardableResult
  static func press(_ element: AXUIElement) -> Bool {
    AXUIElementPerformAction(element, kAXPressAction as CFString) == .success
  }

  /// Where the centre of a control is on screen, through the picture.
  ///
  /// - Parameters:
  ///   - picture: The frame of the window's picture on the real display.
  static func onScreenCenter(pid: Int32, role: String, title: String? = nil, placeholder: String? = nil, picture: CGRect) -> CGPoint? {
    let app = AXUIElementCreateApplication(pid)
    var windows: CFTypeRef?
    AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &windows)
    guard let window = (windows as? [AXUIElement])?.first, let windowFrame = frame(of: window),
      let control = find(window, role: role, title: title, placeholder: placeholder), let controlFrame = frame(of: control)
    else { return nil }
    // The picture shows the window scaled by this much.
    let scale = picture.width / windowFrame.width
    return CGPoint(
      x: picture.minX + (controlFrame.midX - windowFrame.minX) * scale, y: picture.minY + (controlFrame.midY - windowFrame.minY) * scale)
  }
}

// MARK: Screen

/// The colour of one point of the screen, read from a screenshot.
func screenColor(at point: CGPoint) -> (red: Int, green: Int, blue: Int)? {
  let path = "/tmp/multi-scale-gates-\(getpid())-probe.png"
  // A file of an earlier look must not pass for this one when the capture fails.
  try? FileManager.default.removeItem(atPath: path)
  let capture = Process()
  capture.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  capture.arguments = ["-x", "-R", "\(Int(point.x) - 2),\(Int(point.y) - 2),4,4", path]
  guard (try? capture.run()) != nil else { return nil }
  capture.waitUntilExit()
  defer { try? FileManager.default.removeItem(atPath: path) }
  guard capture.terminationStatus == 0 else { return nil }
  guard let data = try? Data(contentsOf: URL(fileURLWithPath: path)), let image = NSBitmapImageRep(data: data),
    let color = image.colorAt(x: image.pixelsWide / 2, y: image.pixelsHigh / 2)?.usingColorSpace(.sRGB)
  else { return nil }
  return (Int(color.redComponent * 255), Int(color.greenComponent * 255), Int(color.blueComponent * 255))
}

let mainBounds = CGDisplayBounds(CGMainDisplayID())

/// Whether a frame lies on the main display.
func isOnMainDisplay(_ frame: CGRect) -> Bool {
  mainBounds.contains(CGPoint(x: frame.midX, y: frame.midY))
}

/// The frames of the on-screen windows owned by any of the given processes,
/// in global coordinates.
///
/// Read from the window server, which needs no permission of its own: the
/// size and the place of a window say what no log line can — whether anybody
/// can see it. A notice whose measurement collapses is a window hundreds of
/// points high reaching past the screen's edge while its log line reads fine.
func windowFrames(of pids: [Int32]) -> [CGRect] {
  guard let list = CGWindowListCopyWindowInfo(.optionOnScreenOnly, kCGNullWindowID) as? [[String: Any]] else { return [] }
  return list.compactMap { entry in
    guard let pid = entry[kCGWindowOwnerPID as String] as? Int, pids.contains(Int32(pid)),
      let bounds = entry[kCGWindowBounds as String] as? [String: Any],
      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
    else { return nil }
    return frame
  }
}

/// How many pipes `replayd`, the capture service of macOS, holds open, or
/// `nil` when that cannot be read.
///
/// A capture stream costs the service nine pipes, which it closes when the
/// stream stops. A stop that overtakes a new list of windows leaves them
/// open for good, also after the tool has ended (measured on macOS 26.5.2).
/// The service may hold 256 files: once they are used up, no capture on the
/// Mac delivers a frame, for any app, until the user logs out. So a gate
/// that changes levels compares this number before and after.
func captureServicePipes() -> Int? {
  var all = [pid_t](repeating: 0, count: 8192)
  let listed = proc_listallpids(&all, Int32(MemoryLayout<pid_t>.stride * all.count))
  guard listed > 0 else { return nil }
  let service = all.prefix(Int(listed)).first { pid in
    guard pid > 0 else { return false }
    var name = [CChar](repeating: 0, count: 256)
    return proc_name(pid, &name, UInt32(name.count)) > 0 && String(cString: name) == "replayd"
  }
  // No service running: it holds nothing.
  guard let service else { return 0 }
  let size = proc_pidinfo(service, PROC_PIDLISTFDS, 0, nil, 0)
  guard size > 0 else { return nil }
  // Room for files that are opened between the two calls.
  let room = Int(size) / MemoryLayout<proc_fdinfo>.stride + 64
  var files = [proc_fdinfo](repeating: proc_fdinfo(), count: room)
  let used = proc_pidinfo(service, PROC_PIDLISTFDS, 0, &files, Int32(MemoryLayout<proc_fdinfo>.stride * room))
  guard used > 0 else { return nil }
  return files.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride).filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) }.count
}

/// Whether a point lies on the one of the tool's displays that holds a window.
///
/// "Not on the main display" is not enough on a Mac with a second real
/// display: a click sent there would land in a real window. And "on one of
/// the tool's displays" is not enough between two levels: coming from
/// another fixture's level, the pointer is on such a display before it has
/// moved at all.
///
/// - Parameters:
///   - point: Where the pointer is.
///   - window: The frame of the window that is to be clicked, on its level's display.
func isOnDisplay(of window: CGRect, _ point: CGPoint) -> Bool {
  var count: UInt32 = 0
  var ids = [CGDirectDisplayID](repeating: 0, count: 8)
  guard CGGetDisplaysWithPoint(point, 8, &ids, &count) == .success else { return false }
  let center = CGPoint(x: window.midX, y: window.midY)
  // The vendor and product numbers the keeper gives its displays ("LS", "MS").
  return ids.prefix(Int(count)).contains {
    CGDisplayVendorNumber($0) == 0x4C53 && CGDisplayModelNumber($0) == 0x4D53 && CGDisplayBounds($0).contains(center)
  }
}

/// Whether the pointer is on the level that shows a fixture's window.
func pointerIsOnLevel(of fixture: Fixture) -> Bool {
  guard let pointer = CGEvent(source: nil)?.location, let window = fixture.frame() else { return false }
  return isOnDisplay(of: window, pointer)
}

/// How many of the tool's own displays exist right now, or `nil` when the
/// list of displays could not be read: "could not look" is not "none".
///
/// Counted by the identity the keeper gives them, not as "every display but
/// one": a Mac with two real displays has two left when the tool's are gone.
func toolDisplayCount() -> Int? {
  toolDisplays()?.count
}

/// Whether the middle of a frame is on the tool's display for a level of
/// the main display: one of the tool's own, and as wide as that level.
///
/// A level's display is as wide as the main display's usable area divided
/// by the zoom, in whole points. An idle slot is already sized for the step
/// it speculatively carries, and a level of another step has another width.
func isOnLevel(_ frame: CGRect, percent: Int) -> Bool {
  guard let displays = toolDisplays() else { return false }
  let usable = NSScreen.screens.first?.visibleFrame.width ?? mainBounds.width
  let width = (usable * 100 / CGFloat(percent)).rounded()
  return displays.contains { display in
    let bounds = CGDisplayBounds(display)
    return bounds.contains(CGPoint(x: frame.midX, y: frame.midY)) && abs(bounds.width - width) <= 1
  }
}

/// The tool's own displays that exist right now, by their numbers, or `nil`
/// when the list of displays could not be read.
func toolDisplays() -> Set<CGDirectDisplayID>? {
  var count: UInt32 = 0
  guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
  guard count > 0 else { return [] }
  var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
  guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
  // The vendor and product numbers the keeper gives its displays ("LS", "MS").
  // Written out here: the gates look at the product from outside and share no code with it.
  return Set(ids.prefix(Int(count)).filter { CGDisplayVendorNumber($0) == 0x4C53 && CGDisplayModelNumber($0) == 0x4D53 })
}

/// Brings a fixture to the front and makes sure it is there.
///
/// Keys go to whichever app is in front. A gate never types or presses a
/// shortcut unless that app is the fixture, so nothing can land in another app.
func bringToFront(_ fixture: Fixture) throws {
  let isFront = { NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.pid }
  if !isFront() { NSRunningApplication(processIdentifier: fixture.pid)?.activate(options: [.activateAllWindows]) }
  try expect(wait(upTo: 3, until: isFront), "the fixture did not come to the front, so no key was sent; another app is using this Mac")
}

// MARK: Gates

/// Zoom steps through the product: the window leaves, its picture stays, reset is exact.
func gateSteps(_ harness: Harness) throws -> [String] {
  let home = CGRect(x: 220, y: 260, width: 900, height: 600)
  let fixture = try harness.startFixture("A", frame: home)
  try harness.startAgent()
  // Slot creation is deliberately paid while the agent starts. The measured
  // first zoom is the one after that preparation, not a key raced against it.
  try expect(wait(upTo: 5, until: { toolDisplays()?.isEmpty == false }), "the display slots were not prepared")
  // The displays appear before their final modes settle.
  Thread.sleep(forTimeInterval: 1)
  var evidence: [String] = []
  // The lower half of the fixture is plain red; this point stays inside it at every step.
  let probe = CGPoint(x: home.midX, y: home.maxY - 80)
  // Before the first capture: what the capture service holds without the tool.
  let pipesBefore = captureServicePipes()

  // The fixture's colour of the moment. It starts red and turns at SIGUSR2.
  var green = false
  for percent in [110, 125, 150, 175] {
    let started = Date()
    let reply = harness.cli(["zoom", "multi-scale-fixture", "\(percent)"])
    let took = Int(Date().timeIntervalSince(started) * 1000)
    try expect(reply.code == 0, "zoom \(percent) failed: \(reply.output)")
    // On this step's level, not left on the one before: the window is on
    // the display of the tool's that has this step's width (off the main
    // display would also be true on a second real one, and "one of the
    // tool's" of an idle slot) and has the size of this percentage. The
    // fixture does not get smaller than 500 by 360 points.
    let wanted = CGSize(width: max(home.width * 100 / CGFloat(percent), 500), height: max(home.height * 100 / CGFloat(percent), 360))
    var frame = fixture.frame()
    let placed = wait(upTo: 2) {
      frame = fixture.frame()
      guard let frame else { return false }
      return isOnLevel(frame, percent: percent) && abs(frame.width - wanted.width) <= 2 && abs(frame.height - wanted.height) <= 2
    }
    try expect(
      placed,
      "at \(percent)% the window is at \(String(describing: frame)), not on the level's display at \(Int(wanted.width))x\(Int(wanted.height))")
    // The picture must be there, and it must be live. Red alone would not
    // say so: a still of the step before is red too. So the fixture changes
    // its colour now, after the step, and the screen has to show the new one.
    green.toggle()
    kill(fixture.pid, SIGUSR2)
    var color = screenColor(at: probe)
    let shown = wait(upTo: 3) {
      color = screenColor(at: probe)
      return color.map { green ? $0.green > 150 && $0.red < 130 : $0.red > 180 && $0.green < 130 } ?? false
    }
    try expect(
      shown,
      "at \(percent)% the screen does not show the window's live picture at (\(Int(probe.x)),\(Int(probe.y))): the fixture turned "
        + "\(green ? "green" : "red"), and the screen shows \(String(describing: color))")
    let size = frame?.size ?? .zero
    evidence.append("\(percent)%: window \(Int(size.width))x\(Int(size.height)) on its level's display, live picture on screen, \(took) ms")
  }
  let out = harness.cli(["zoom", "multi-scale-fixture", "out"])
  try expect(out.code == 0 && out.output.contains("150%"), "zoom out from 175% did not give 150%: \(out.output)")
  let reset = harness.cli(["zoom", "multi-scale-fixture", "reset"])
  try expect(reset.code == 0, "reset failed: \(reset.output)")
  try expect(wait(upTo: 2) { fixture.frame() == home }, "after reset the window is at \(String(describing: fixture.frame())), not at \(home)")
  evidence.append("reset: window back at (220,260 900x600) exactly")
  let status = harness.cli(["status"]).output
  try expect(status.contains("windows away from their real frames: 0"), "status after reset: \(status)")
  // Five captures were started and stopped, four of them at a change of
  // level. None may be left in the capture service: see ``captureServicePipes()``.
  if let pipesBefore {
    var pipesAfter = captureServicePipes()
    let closed = wait(upTo: 5) {
      pipesAfter = captureServicePipes()
      return pipesAfter == pipesBefore
    }
    try expect(
      closed,
      "the changes of level left pipes open in replayd, the capture service: \(pipesBefore) before, "
        + "\(pipesAfter.map(String.init) ?? "unreadable") after (another app that started or stopped a capture meanwhile also changes the count)")
    evidence.append("five captures started and stopped: no pipe left open in replayd, the capture service (\(pipesBefore) before and after)")
  } else {
    evidence.append("the open files of replayd could not be read: the check for pipes left open was not made")
  }
  return evidence
}

/// The zoom keys through the event tap, pressed as a keyboard would.
func gateKeys(_ harness: Harness) throws -> [String] {
  let home = CGRect(x: 220, y: 260, width: 900, height: 600)
  let fixture = try harness.startFixture("A", frame: home)
  try harness.startAgent()
  guard let plus = Key.producing("+"), let minus = Key.producing("-"), let zero = Key.producing("0") else {
    throw GateFailure(message: "the keyboard layout has no key for +, - or 0")
  }
  let input = Input()
  // Also when the gate fails half way: no modifier stays held on this Mac.
  defer { input.releaseModifiers() }
  try bringToFront(fixture)
  // The fixture's menus are read in the background when it comes to the front.
  nap(1.5)
  var evidence: [String] = []
  // Every press goes to the app in front, so the fixture must be that app each time.
  func press(_ key: Key, control: Bool = false, option: Bool = false) throws {
    try bringToFront(fixture)
    input.press(key, control: control, option: option)
  }

  func percent() -> Int {
    let status = harness.cli(["status"]).output
    guard let range = status.range(of: "(\(Harness.fixtureID)): ") else { return 100 }
    return Int(status[range.upperBound...].prefix { $0.isNumber }) ?? 100
  }

  try press(plus)
  try expect(wait(upTo: 6) { percent() == 110 }, "Command-plus did not zoom the fixture to 110%; it is at \(percent())%")
  evidence.append("Command-plus in an app without its own: 110%")
  // Five quick presses fold into one step to the last value.
  try bringToFront(fixture)
  for press in 1...5 {
    // Before each one, not only the first: a press goes to whichever app is
    // in front, and one that came forward in between would get the rest.
    try expect(
      NSWorkspace.shared.frontmostApplication?.processIdentifier == fixture.pid,
      "another app came to the front before press \(press) of 5; the rest was not sent")
    input.press(plus)
    nap(0.03)
  }
  try expect(wait(upTo: 8) { percent() == 175 }, "five quick presses did not end at 175%; the fixture is at \(percent())%")
  evidence.append("five quick presses: 175%, the largest step")
  try press(minus)
  try expect(wait(upTo: 4) { percent() == 150 }, "Command-minus did not give 150%; the fixture is at \(percent())%")
  try press(plus, control: true)
  try expect(wait(upTo: 4) { percent() == 175 }, "Control-Command-plus did not give 175%; the fixture is at \(percent())%")
  evidence.append("Command-minus and Control-Command-plus: 150%, then 175%")
  try press(zero)
  try expect(wait(upTo: 4) { percent() == 100 && fixture.frame() == home }, "Command-0 did not reset the fixture; it is at \(percent())%")
  evidence.append("Command-0: back at 100%, window at its exact frame")
  // The key that puts every window back, with a zoomed app: it has to
  // restore what is zoomed, and not only what an earlier restore left away.
  try press(plus)
  try expect(wait(upTo: 6) { percent() == 110 }, "Command-plus did not zoom the fixture again; it is at \(percent())%")
  try press(zero, control: true, option: true)
  try expect(
    wait(upTo: 4) { percent() == 100 && fixture.frame() == home },
    "Control-Option-Command-0 did not put the zoomed window back; the fixture is at \(percent())%, at \(String(describing: fixture.frame()))")
  evidence.append("Control-Option-Command-0: the zoomed window back at its exact frame")
  // What the gate pressed, it let go of: a modifier that stays held turns
  // every later click on this Mac into a Command-click or an Option-click.
  let held = CGEventSource.flagsState(.hidSystemState).intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
  try expect(held.isEmpty, "a modifier key is still held after the gate's presses (flags \(held.rawValue))")
  evidence.append("no modifier key left held")
  return evidence
}

/// Clicks, typing and crossing between two zoomed apps, through the pointer bridge.
func gateBridge(_ harness: Harness) throws -> [String] {
  let frameA = CGRect(x: 60, y: 140, width: 800, height: 560)
  let frameB = CGRect(x: 900, y: 220, width: 760, height: 520)
  let a = try harness.startFixture("A", frame: frameA)
  let b = try harness.startFixture("B", frame: frameB)
  try harness.startAgent()
  let input = Input()
  defer { input.restore() }
  var evidence: [String] = []

  // Two fixtures cannot be told apart by name, so each is named by its process number.
  for (fixture, percent) in [(a, 125), (b, 150)] {
    let reply = harness.cli(["zoom", "pid:\(fixture.pid)", "\(percent)"])
    try expect(reply.code == 0, "zoom \(percent) failed: \(reply.output)")
    try expect(wait(upTo: 3) { fixture.frame().map { !isOnMainDisplay($0) } ?? false }, "a fixture did not move to its level")
  }
  nap(0.8)

  // Where the cursor is on screen while the pointer is on a fixture's level:
  // the picture shows the level's display scaled, anchored at the window.
  input.locate = { pointer in
    for (fixture, picture) in [(a, frameA), (b, frameB)] {
      guard let window = Controls.windowFrame(pid: fixture.pid), !isOnMainDisplay(window) else { continue }
      var count: UInt32 = 0
      var display: CGDirectDisplayID = 0
      // The fixture's level is the display its window is on.
      guard CGGetDisplaysWithPoint(CGPoint(x: window.midX, y: window.midY), 1, &display, &count) == .success, count == 1,
        CGDisplayBounds(display).contains(pointer)
      else { continue }
      let scale = picture.width / window.width
      return CGPoint(x: picture.minX + (pointer.x - window.minX) * scale, y: picture.minY + (pointer.y - window.minY) * scale)
    }
    return nil
  }

  func point(_ fixture: Fixture, _ picture: CGRect, role: String, title: String? = nil, placeholder: String? = nil) throws -> CGPoint {
    guard let point = Controls.onScreenCenter(pid: fixture.pid, role: role, title: title, placeholder: placeholder, picture: picture) else {
      throw GateFailure(message: "a control of the fixture was not found through Accessibility")
    }
    return point
  }

  // Clicks on the picture of each app's button, crossing from one level to the other and back.
  var sent = (a: 0, b: 0)
  for _ in 0..<3 {
    // A, B, A, B, A, B: five crossings from one level to the other.
    for (fixture, picture) in [(a, frameA), (b, frameB)] {
      input.move(to: try point(fixture, picture, role: kAXButtonRole as String, title: "Count"))
      // No click is sent unless the pointer is on the level of this very
      // fixture: a click that missed would land on whatever real window is
      // behind the picture, on a second real display, or in the other fixture.
      try expect(
        wait(upTo: 1) { pointerIsOnLevel(of: fixture) },
        "the pointer did not enter the level over the picture of a button; it is at \(CGEvent(source: nil)?.location ?? .zero)")
      for click in 1...5 {
        // Before each one, not only the first: a pointer that something
        // moved between two clicks would send the next one elsewhere.
        guard let window = fixture.frame() else { throw GateFailure(message: "the fixture's window was not found before click \(click) of 5") }
        try expect(
          input.click { isOnDisplay(of: window, $0) },
          "the pointer left the level before click \(click) of 5; it is at \(CGEvent(source: nil)?.location ?? .zero)")
      }
      if fixture === a { sent.a += 5 } else { sent.b += 5 }
    }
  }
  nap(0.3)
  let got = (a: a.count(" CLICK "), b: b.count(" CLICK "))
  try expect(got.a == sent.a && got.b == sent.b, "clicks sent \(sent.a) and \(sent.b), received \(got.a) and \(got.b)")
  evidence.append("\(sent.a + sent.b) of \(sent.a + sent.b) clicks on the pictures reached the two zoomed windows, across 5 crossings between levels")

  // Typing follows a click on the picture of the text field. The field is
  // B's, and B is the app in front after that click: a click on a picture
  // brings the app of its window forward, as a click on the window would.
  // (For a long time it did not in this gate, and a comment here said that
  // posted clicks never do. The keys gate before it had left Command held,
  // so these were Command-clicks, which leave the order of apps alone.)
  // Typed text goes to whichever app is in front, so that is checked.
  input.move(to: try point(b, frameB, role: kAXTextFieldRole as String, placeholder: "type here"))
  try expect(
    wait(upTo: 1) { pointerIsOnLevel(of: b) },
    "the pointer did not enter the level over the picture of the text field")
  guard let fieldWindow = b.frame() else { throw GateFailure(message: "the fixture's window was not found before the click on its field") }
  try expect(input.click { isOnDisplay(of: fieldWindow, $0) }, "the pointer left the level before the click on the text field")
  try bringToFront(b)
  try expect(
    input.type("zoom 150") { NSWorkspace.shared.frontmostApplication?.processIdentifier == b.pid },
    "another app came to the front while the gate typed; the rest was not sent")
  try expect(wait(upTo: 2) { b.text() == "zoom 150" }, "typed text arrived as \(String(describing: b.text()))")
  evidence.append("text typed after a click on the picture arrived in the zoomed window's field")

  // Leaving the picture returns the real pointer to the real display.
  input.move(to: CGPoint(x: frameB.midX, y: 80))
  let after = CGEvent(source: nil)?.location ?? .zero
  try expect(mainBounds.contains(after), "after leaving the picture the pointer is at \(after), not on the real display")
  evidence.append("moving off the picture returned the pointer to the real display")

  for fixture in [a, b] { harness.cli(["zoom", "pid:\(fixture.pid)", "reset"]) }
  try expect(
    wait(upTo: 3) { a.frame() == frameA && b.frame() == frameB },
    "after reset the fixtures are at \(String(describing: a.frame())) and \(String(describing: b.frame()))")
  evidence.append("both windows back at their exact frames")
  return evidence
}

/// The agent is killed while a window is zoomed; the keeper and restore-only put it back.
func gateCrash(_ harness: Harness) throws -> [String] {
  let home = CGRect(x: 220, y: 260, width: 900, height: 600)
  // The tool's displays that are there before this gate's agent makes any:
  // a developer's own agent may hold some, and they are not this gate's to judge.
  guard let displaysBefore = toolDisplays() else { throw GateFailure(message: "the displays could not be listed") }
  let fixture = try harness.startFixture("A", frame: home)
  try harness.startAgent()
  let reply = harness.cli(["zoom", "multi-scale-fixture", "125"])
  try expect(reply.code == 0, "zoom 125 failed: \(reply.output)")
  try expect(wait(upTo: 2) { fixture.frame().map { !isOnMainDisplay($0) } ?? false }, "the window did not move to its level")
  nap(0.5)
  guard let agent = harness.agent else { throw GateFailure(message: "no agent") }
  // The displays this gate's agent made: the ones that were not there before.
  guard let ownDisplays = toolDisplays().map({ $0.subtracting(displaysBefore) }), !ownDisplays.isEmpty else {
    throw GateFailure(message: "none of the tool's displays appeared for this gate's zoom")
  }

  let killed = Date()
  kill(agent.processIdentifier, SIGKILL)
  try expect(wait(upTo: 2) { fixture.frame() == home }, "2 seconds after the kill the window is at \(String(describing: fixture.frame()))")
  let took = Int(Date().timeIntervalSince(killed) * 1000)

  // Restore-only tells the user and then ends by itself; the keeper removes its displays.
  // Anchored at the executable: a shell whose command line merely mentions the words must not count.
  let restoreOnly = "^" + NSRegularExpression.escapedPattern(for: harness.binaries.appendingPathComponent("multi-scale").path) + " restore-only"
  // Its restore is in the log before its end is waited for: "no such
  // process" is also true of a run that has not started yet.
  try expect(
    wait(upTo: 5) { harness.agentLog().contains("restore-only: restored 1 of 1 windows") },
    "the log does not show the restore of restore-only mode 5 seconds after the window came back")
  // The notice about the unexpected quit, while it is up: a small window of
  // restore-only's, all of it within the real display's height. The crash
  // notice is the one notice that must reach the user, and it is up in the
  // very moment the virtual displays go away: measured for a width of next
  // to nothing on a later layout pass, it grew to hundreds of points and
  // past the screen's upper edge, and nobody ever saw it (found in the
  // virtual machine, where no capture showed the notice the log swore to).
  try expect(
    wait(upTo: 4) {
      windowFrames(of: Harness.pids(matching: restoreOnly)).contains {
        $0.height < 200 && $0.minY >= mainBounds.minY && $0.maxY <= mainBounds.maxY
      }
    },
    "no notice window of restore-only is small and within the real display: \(windowFrames(of: Harness.pids(matching: restoreOnly)))")
  try expect(wait(upTo: 20) { !Harness.isRunning(restoreOnly) }, "restore-only is still running 20 seconds after the kill")
  // This gate's own displays, by their numbers: a count of all the tool's
  // displays would also come out right when this gate left one and another
  // agent removed one of its own in the same moment.
  try expect(
    wait(upTo: 8) { toolDisplays().map { $0.isDisjoint(with: ownDisplays) } ?? false },
    "\(toolDisplays().map { String($0.intersection(ownDisplays).count) } ?? "an unknown number") of this gate's "
      + "\(ownDisplays.count) displays are still there after the restore")

  // A crash of restore-only itself, after it put the window back: the keeper
  // starts it again, and the second try ends with nothing left to do, the
  // displays removed all the same.
  try harness.startAgent()
  let rezoom = harness.cli(["zoom", "multi-scale-fixture", "125"])
  try expect(rezoom.code == 0, "the second zoom 125 failed: \(rezoom.output)")
  try expect(wait(upTo: 2) { fixture.frame().map { !isOnMainDisplay($0) } ?? false }, "the window did not move to its level again")
  nap(0.5)
  guard let agentAgain = harness.agent else { throw GateFailure(message: "no agent for the second kill") }
  guard let displaysSecond = toolDisplays().map({ $0.subtracting(displaysBefore) }), !displaysSecond.isEmpty else {
    throw GateFailure(message: "none of the tool's displays appeared for the second zoom")
  }
  kill(agentAgain.processIdentifier, SIGKILL)
  // The window back at its frame is the restore's own work: restore-only
  // that far has put everything back and is killed before it can end itself.
  try expect(wait(upTo: 5) { fixture.frame() == home }, "the window did not come back after the second kill")
  let stranded = Harness.pids(matching: restoreOnly)
  try expect(!stranded.isEmpty, "restore-only is not running after the second kill of the agent")
  for pid in stranded { kill(pid, SIGKILL) }
  // The keeper's retry: another restore-only comes, does nothing, and ends;
  // then the keeper removes the displays. The retry waits two seconds first.
  try expect(wait(upTo: 10) { harness.keeperLog().contains("restore-only was ended by signal") }, "the keeper did not try the restore again")
  try expect(
    wait(upTo: 15) { toolDisplays().map { $0.isDisjoint(with: displaysSecond) } ?? false },
    "\(toolDisplays().map { String($0.intersection(displaysSecond).count) } ?? "an unknown number") of the second zoom's displays "
      + "are still there after restore-only was killed")
  try expect(fixture.frame() == home, "the window is not at its exact frame after restore-only was killed: \(String(describing: fixture.frame()))")
  return [
    "kill -9 of the agent at 125%: window back at its exact frame after \(took) ms; the notice of the unexpected quit was small and on the real display; restore-only ended by itself; no virtual display left",
    "restore-only killed after it put the window back: the keeper started it again, and the displays went with the second try",
  ]
}

/// Three zoomed apps stop answering for half a minute.
///
/// An app that hangs is everyday life on a Mac, and every request to it costs
/// the engine a second. The periodic check asks each zoomed app, so with
/// three such apps one check takes longer than the time to the next one.
/// Checks that queue up behind each other make everything else wait: a
/// question from the command line here, a zoom key for a healthy app in real
/// use. The gate asks a question half a minute into the hang and takes the
/// time: a queue of checks makes it wait about fifteen seconds (measured
/// without the limit of one check in waiting: 16.7 seconds after 30, and 32
/// after 60). The agent must also still run, because a busy engine is not a
/// hanging one, and afterwards every window must go back.
func gateHang(_ harness: Harness) throws -> [String] {
  let homes = [
    CGRect(x: 200, y: 200, width: 700, height: 480), CGRect(x: 280, y: 260, width: 700, height: 480),
    CGRect(x: 360, y: 320, width: 700, height: 480),
  ]
  var fixtures: [Fixture] = []
  for (index, home) in homes.enumerated() { fixtures.append(try harness.startFixture("H\(index + 1)", frame: home)) }
  try harness.startAgent()
  for fixture in fixtures {
    let reply = harness.cli(["zoom", "pid:\(fixture.pid)", "125"])
    try expect(reply.code == 0, "zoom 125 of process \(fixture.pid) failed: \(reply.output)")
  }
  try expect(
    wait(upTo: 2) { fixtures.allSatisfy { $0.frame().map { !isOnMainDisplay($0) } ?? false } }, "not every window moved to its level")

  // From here on no request to the three apps is answered. Whatever happens,
  // they run again before the gate ends: a stopped process cannot be ended.
  for fixture in fixtures { kill(fixture.pid, SIGSTOP) }
  defer { for fixture in fixtures { kill(fixture.pid, SIGCONT) } }
  nap(30)
  guard let agent = harness.agent, agent.isRunning else {
    throw GateFailure(message: "the agent ended while the three apps did not answer")
  }
  let asked = Date()
  let status = harness.cli(["status"])
  let took = Date().timeIntervalSince(asked)
  try expect(status.code == 0, "`status` failed during the hang: \(status.output)")
  // One check in progress and one in waiting cost at most six seconds with
  // three silent apps (measured: 4.4 s). A queue of checks costs about fifteen
  // by now (measured without the limit: 16.7 s).
  try expect(
    took < 8, "30 seconds into the hang `status` took \(String(format: "%.1f", took)) s: the periodic checks queue up behind each other")

  for fixture in fixtures { kill(fixture.pid, SIGCONT) }
  nap(1.5)
  for fixture in fixtures {
    let reply = harness.cli(["zoom", "pid:\(fixture.pid)", "reset"])
    try expect(reply.code == 0, "reset of process \(fixture.pid) failed: \(reply.output)")
  }
  for (fixture, home) in zip(fixtures, homes) {
    try expect(
      wait(upTo: 2) { fixture.frame() == home },
      "after the reset a window is at \(String(describing: fixture.frame())), not at its real frame")
  }
  return [
    "three zoomed apps did not answer for 30 seconds: the agent kept running and `status` answered in \(String(format: "%.1f", took)) s",
    "once they ran again, all three windows went back to their exact frames",
  ]
}

/// The first-run demo, in which the tool zooms a window of its own, and
/// where the tool's own windows open while an app is zoomed.
///
/// The demo is the first thing a new user does. It has a gate of its own
/// because the tool's windows take another road through Accessibility than
/// every other app's: the request is served inside the agent, on the thread
/// that makes it. Off the main thread that ended the agent at the first
/// Command-plus. This gate posts no input: it uses the command line and
/// presses controls through Accessibility.
func gateDemo(_ harness: Harness) throws -> [String] {
  var evidence: [String] = []
  try harness.startAgent(setup: true)
  guard let agent = harness.agent else { throw GateFailure(message: "no agent") }
  let pid = agent.processIdentifier
  func window(_ title: String) -> CGRect? { Controls.windows(pid: pid).first { $0.title == title }?.frame }
  func setupFrame() -> CGRect? { window("Set up multi-scale") }

  // 1. A first run opens the setup window, on the real display.
  try expect(wait(upTo: 5) { setupFrame() != nil }, "the setup window did not open on a first run")
  guard let home = setupFrame() else { throw GateFailure(message: "the setup window went away") }
  try expect(isOnMainDisplay(home), "the setup window opened at \(home), which is not on the main display")

  // 2. The tool zooms its own window, twice. The second step proves that the
  // picture, a window of the tool as large as the screen, is not taken for content.
  for percent in [110, 125] {
    let reply = harness.cli(["zoom", "pid:\(pid)", "in"])
    try expect(agent.isRunning, "the agent ended when it zoomed its own window to \(percent)%")
    try expect(reply.code == 0 && reply.output.contains("\(percent)%"), "zooming the demo window to \(percent)% failed: \(reply.output)")
    try expect(wait(upTo: 2) { setupFrame().map { !isOnMainDisplay($0) } ?? false }, "at \(percent)% the demo window is not on its level's display")
    // The HUD stays on the real display, over the window's picture.
    let picture = CGRect(x: home.minX, y: home.minY, width: home.width * CGFloat(percent) / 100, height: home.height * CGFloat(percent) / 100)
    var hud: CGRect?
    let shown = wait(upTo: 2) {
      hud = Controls.windows(pid: pid).map(\.frame).first { $0.height < 100 && $0.width >= 200 && $0.width <= 460 }
      return hud != nil
    }
    try expect(shown, "no HUD followed the zoom to \(percent)%")
    if let hud {
      try expect(
        isOnMainDisplay(hud) && abs(hud.midX - picture.midX) <= 2 && abs(hud.minY - (picture.minY + 24)) <= 2,
        "at \(percent)% the HUD is at \(hud), not over the picture at \(picture)")
    }
    // Let the HUD go before the next step, so that the next one is a new one.
    nap(1.6)
  }
  evidence.append("the tool zoomed its own demo window to 110% and 125%; the HUD stayed on the real display, over the picture")

  // 3. "Done" puts the window back first and closes it then. The tool is not zoomed afterwards.
  guard let done = Controls.button(pid: pid, title: "Done") else { throw GateFailure(message: "the demo shows no Done button after the zoom") }
  Controls.press(done)
  try expect(wait(upTo: 5) { setupFrame() == nil }, "the setup window is still open 5 seconds after Done")
  let status = harness.cli(["status"]).output
  try expect(status.contains("zoomed apps: none"), "after Done the tool is still zoomed:\n\(status)")
  try expect(status.contains("windows away from their real frames: 0; waiting to be restored: 0"), "after Done a window is still away:\n\(status)")
  try expect(agent.isRunning, "the agent ended after Done")
  evidence.append("Done: the window went back, then closed; nothing is zoomed and no window is away")

  // 4. With an app zoomed and in front, the menu bar that is active belongs
  // to that app's display. The popover and Settings still open on the real one.
  let fixture = try harness.startFixture("A", frame: CGRect(x: 220, y: 260, width: 900, height: 600))
  let zoom = harness.cli(["zoom", "pid:\(fixture.pid)", "125"])
  try expect(zoom.code == 0, "zoom 125 failed: \(zoom.output)")
  try expect(wait(upTo: 2) { fixture.frame().map { !isOnMainDisplay($0) } ?? false }, "the fixture's window did not move to its level")
  try bringToFront(fixture)
  nap(0.5)
  guard let item = Controls.menuBarItem(pid: pid) else { throw GateFailure(message: "the agent has no menu bar item") }
  Controls.press(item)
  var settingsButton: AXUIElement?
  try expect(
    wait(upTo: 3) {
      settingsButton = Controls.button(pid: pid, title: "Settings…")
      return settingsButton != nil
    }, "the popover did not open")
  if let settingsButton, let frame = Controls.frame(of: settingsButton) {
    try expect(isOnMainDisplay(frame), "the popover opened at \(frame), which is not on the main display")
    Controls.press(settingsButton)
  }
  try expect(wait(upTo: 3) { window("multi-scale Settings") != nil }, "the Settings window did not open")
  if let settings = window("multi-scale Settings") {
    try expect(isOnMainDisplay(settings), "Settings opened at \(settings), which is not on the main display")
  }
  evidence.append("with a zoomed app in front, the popover and Settings opened on the real display")

  // 5. Quit with Settings open: the agent puts the window back and ends by itself.
  harness.cli(["quit"])
  try expect(wait(upTo: 5) { !agent.isRunning }, "the agent is still running 5 seconds after quit")
  try expect(
    agent.terminationReason == .exit && agent.terminationStatus == 0,
    "the agent ended with status \(agent.terminationStatus) (\(agent.terminationReason == .exit ? "exit" : "signal"))")
  try expect(
    wait(upTo: 2) { fixture.frame() == CGRect(x: 220, y: 260, width: 900, height: 600) }, "after quit the fixture is at \(String(describing: fixture.frame()))")
  evidence.append("quit with Settings open: the agent ended by itself with status 0 and the window is back at its exact frame")
  return evidence
}

// MARK: Run

guard AXIsProcessTrusted() else {
  print("multi-scale-gates: Accessibility is not granted to this terminal, so no input can be posted")
  print("  fix: grant Accessibility to the terminal in System Settings, then run the gates again")
  exit(3)
}

let arguments = Array(CommandLine.arguments.dropFirst())
let gates: [(name: String, title: String, run: (Harness) throws -> [String])] = [
  ("steps", "zoom steps through the product", gateSteps),
  ("keys", "zoom keys through the event tap", gateKeys),
  ("bridge", "clicks and typing through the pointer bridge", gateBridge),
  ("crash", "recovery after the agent is killed", gateCrash),
  ("hang", "zoomed apps that stop answering", gateHang),
  ("demo", "the first-run demo and the tool's own windows", gateDemo),
]
let known = Set(gates.map(\.name))
if let unknown = arguments.first(where: { !known.contains($0) }) {
  print("multi-scale-gates: there is no gate named \"\(unknown)\"")
  print("  fix: use one or more of: \(gates.map(\.name).joined(separator: ", "))")
  exit(2)
}
let chosen = arguments.isEmpty ? gates : gates.filter { arguments.contains($0.name) }

// The fixtures are placed at fixed frames that need this much room.
guard mainBounds.width >= 1700, mainBounds.height >= 900 else {
  print("multi-scale-gates: the main display is \(Int(mainBounds.width)) by \(Int(mainBounds.height)) points; the gates need 1700 by 900")
  print("  fix: choose a larger resolution for the display, then run the gates again")
  exit(3)
}

var failed = 0
for gate in chosen {
  let harness = try Harness(gate: gate.name)
  do {
    let evidence = try gate.run(harness)
    print("PASS  \(gate.name): \(gate.title)")
    for line in evidence { print("        \(line)") }
  } catch let failure as GateFailure {
    failed += 1
    print("FAIL  \(gate.name): \(gate.title)")
    print("        \(failure.message)")
    let log = harness.agentLog().split(separator: "\n").filter { !$0.contains("event: ") }.suffix(8)
    for line in log { print("        log: \(line)") }
    print("        logs kept in \(harness.keepLogs())")
  } catch {
    failed += 1
    print("FAIL  \(gate.name): \(error)")
  }
  harness.tearDown()
}
print(failed == 0 ? "all \(chosen.count) gates passed" : "\(failed) of \(chosen.count) gates failed")
exit(failed == 0 ? 0 : 1)
