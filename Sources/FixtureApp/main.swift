// multi-scale-fixture: a window that logs what it receives.
//
// The live gates touch only this app. It has ordinary controls (a text field,
// a button, a pop-up menu, a context menu, a paragraph that wraps) and writes
// one line per event to a log file, so that a gate can prove which process
// received an input and when.
//
// Usage:
//   multi-scale-fixture --log <file> [--title <text>] [--frame x,y,w,h]
//                       [--min-size w,h] [--owns-zoom-keys] [--second-window]
//                       [--fixed-panel]
//
// --frame uses global display coordinates (origin top-left).
// SIGUSR1 opens one more window, which is how a gate makes "a window opened later".

import AppKit

/// The fixture's command line.
struct Options {
  var logPath = "/tmp/multi-scale-fixture.log"
  var title = "multi-scale fixture"
  var frame = CGRect(x: 220, y: 260, width: 900, height: 600)
  var minimumSize = CGSize(width: 500, height: 360)
  var ownsZoomKeys = false
  var secondWindow = false
  var fixedPanel = false

  init(_ arguments: [String]) {
    var index = 0
    func next() -> String? {
      index += 1
      return index < arguments.count ? arguments[index] : nil
    }
    func numbers(_ text: String?) -> [CGFloat] {
      (text ?? "").split(separator: ",").compactMap { Double($0) }.map { CGFloat($0) }
    }
    while index < arguments.count {
      switch arguments[index] {
      case "--log": logPath = next() ?? logPath
      case "--title": title = next() ?? title
      case "--frame":
        let values = numbers(next())
        if values.count == 4 { frame = CGRect(x: values[0], y: values[1], width: values[2], height: values[3]) }
      case "--min-size":
        let values = numbers(next())
        if values.count == 2 { minimumSize = CGSize(width: values[0], height: values[1]) }
      case "--owns-zoom-keys": ownsZoomKeys = true
      case "--second-window": secondWindow = true
      case "--fixed-panel": fixedPanel = true
      default: break
      }
      index += 1
    }
  }
}

/// Appends one line per event to the log file. The time is the system
/// uptime in milliseconds, which other processes can compare with their own.
final class EventLog {
  private let handle: FileHandle?

  init(path: String) {
    FileManager.default.createFile(atPath: path, contents: nil)
    handle = FileHandle(forWritingAtPath: path)
    // Without its log the fixture tells a gate nothing, and the gate would
    // report that no window opened: said here instead, with the path.
    if handle == nil {
      // By its name only: the folder is somebody's, and this line gets pasted into reports.
      let name = (path as NSString).lastPathComponent
      FileHandle.standardError.write(Data("multi-scale-fixture: the log \(name) cannot be written (does its folder exist?)\n".utf8))
      exit(2)
    }
  }

  func write(_ event: String) {
    let milliseconds = ProcessInfo.processInfo.systemUptime * 1000
    handle?.write(Data(String(format: "%.3f %@\n", milliseconds, event).utf8))
  }
}

/// A view with a top-left origin, so that layout reads top to bottom.
final class FlippedView: NSView {
  override var isFlipped: Bool { true }
}

/// The large coloured area: logs clicks and scrolling, and has a context menu.
final class ColorView: NSView {
  var log: EventLog?
  override var isFlipped: Bool { true }

  override func mouseDown(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    log?.write("MOUSEDOWN window=\(window?.windowNumber ?? 0) x=\(Int(point.x)) y=\(Int(point.y))")
  }

  override func mouseDragged(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    log?.write("MOUSEDRAGGED window=\(window?.windowNumber ?? 0) x=\(Int(point.x)) y=\(Int(point.y))")
  }

  override func mouseUp(with event: NSEvent) {
    let point = convert(event.locationInWindow, from: nil)
    log?.write("MOUSEUP window=\(window?.windowNumber ?? 0) x=\(Int(point.x)) y=\(Int(point.y))")
  }

  override func scrollWheel(with event: NSEvent) {
    log?.write("SCROLL window=\(window?.windowNumber ?? 0) dy=\(String(format: "%.1f", event.scrollingDeltaY))")
  }
}

final class FixtureDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
  let options: Options
  let log: EventLog
  var windows: [NSWindow] = []
  var counts: [Int: Int] = [:]
  var labels: [Int: NSTextField] = [:]
  var colors: [Int: ColorView] = [:]
  var extraWindows = 0
  var signalSource: DispatchSourceSignal?
  /// Whether SIGUSR2 has turned the colours around (see ``recolor(_:)``).
  var flipped = false
  var flipSource: DispatchSourceSignal?

  init(options: Options) {
    self.options = options
    log = EventLog(path: options.logPath)
  }

  func applicationDidFinishLaunching(_ notification: Notification) {
    buildMenu()
    log.write("LAUNCHED pid=\(getpid())")
    // The signals first: a gate takes the fixture for ready when it has
    // logged its window, and a signal that arrives before its handler is in
    // place ends the process.
    listenForSignals()
    makeWindow(title: options.title, frame: options.frame, resizable: true)
    if options.secondWindow {
      makeWindow(title: options.title + " 2", frame: options.frame.offsetBy(dx: 60, dy: 60), resizable: true)
    }
    if options.fixedPanel {
      makeWindow(
        title: options.title + " panel", frame: CGRect(x: options.frame.minX + 100, y: options.frame.minY + 100, width: 400, height: 300), resizable: false)
    }
    NSApp.activate(ignoringOtherApps: true)
  }

  /// Takes the two signals the gates send. Called before the first window
  /// is made.
  private func listenForSignals() {
    // SIGUSR1: open one more window, as an app does when the user opens a document.
    signal(SIGUSR1, SIG_IGN)
    let source = DispatchSource.makeSignalSource(signal: SIGUSR1, queue: .main)
    source.setEventHandler { [weak self] in self?.openExtraWindow() }
    source.resume()
    signalSource = source

    // SIGUSR2: every window changes its colour, without a click. A gate
    // sends it after a zoom step: a live picture shows the new colour, and
    // a still that was left on screen keeps the old one.
    signal(SIGUSR2, SIG_IGN)
    let flip = DispatchSource.makeSignalSource(signal: SIGUSR2, queue: .main)
    flip.setEventHandler { [weak self] in
      guard let self else { return }
      flipped.toggle()
      for number in colors.keys { recolor(number) }
      log.write("COLOR flipped=\(flipped)")
    }
    flip.resume()
    flipSource = flip
  }

  /// Gives a window's coloured area its colour of the moment: red, green
  /// after an odd number of clicks, and the other way round after SIGUSR2.
  func recolor(_ number: Int) {
    let green = (counts[number, default: 0] % 2 == 1) != flipped
    CATransaction.begin()
    CATransaction.setDisableActions(true)
    colors[number]?.layer?.backgroundColor = (green ? NSColor.systemGreen : NSColor.systemRed).cgColor
    CATransaction.commit()
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
  func applicationDidBecomeActive(_ notification: Notification) { log.write("ACTIVE") }
  func applicationDidResignActive(_ notification: Notification) { log.write("INACTIVE") }

  // MARK: Windows

  /// Converts a frame in global display coordinates to AppKit's.
  func appKitFrame(_ frame: CGRect) -> NSRect {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    return NSRect(x: frame.minX, y: primaryHeight - frame.maxY, width: frame.width, height: frame.height)
  }

  func openExtraWindow() {
    extraWindows += 1
    let frame = CGRect(x: options.frame.minX + 40 * CGFloat(extraWindows), y: options.frame.minY + 40 * CGFloat(extraWindows), width: 480, height: 320)
    makeWindow(title: options.title + " extra \(extraWindows)", frame: frame, resizable: true)
  }

  @discardableResult
  func makeWindow(title: String, frame: CGRect, resizable: Bool) -> NSWindow {
    var style: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
    if resizable { style.insert(.resizable) }
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: frame.width, height: frame.height), styleMask: style, backing: .buffered, defer: false)
    window.title = title
    window.isReleasedWhenClosed = false
    window.delegate = self
    if resizable { window.minSize = options.minimumSize }
    window.setFrame(appKitFrame(frame), display: true)

    let content = window.contentView!.bounds
    let root = FlippedView(frame: content)
    root.autoresizingMask = [.width, .height]
    window.contentView = root
    let number = window.windowNumber

    let field = NSTextField(frame: NSRect(x: 20, y: 20, width: 300, height: 24))
    field.placeholderString = "type here"
    field.delegate = self
    field.tag = number
    root.addSubview(field)

    let button = NSButton(title: "Count", target: self, action: #selector(countClicked(_:)))
    button.frame = NSRect(x: 20, y: 60, width: 120, height: 32)
    button.tag = number
    root.addSubview(button)

    let label = NSTextField(labelWithString: "count: 0")
    label.frame = NSRect(x: 160, y: 66, width: 120, height: 20)
    root.addSubview(label)
    labels[number] = label

    // A pop-up whose menu is taller than the space below it: it reaches past the window's edge.
    let popup = NSPopUpButton(frame: NSRect(x: 300, y: 62, width: 180, height: 26), pullsDown: false)
    popup.addItems(withTitles: (1...16).map { "Choice \($0)" })
    popup.target = self
    popup.action = #selector(popupChanged(_:))
    popup.tag = number
    root.addSubview(popup)

    let paragraph = NSTextField(
      wrappingLabelWithString:
        "The quick brown fox jumps over the lazy dog. This paragraph wraps to the width of the window, so a narrower window shows more lines. Sphinx of black quartz, judge my vow. Pack my box with five dozen liquor jugs."
    )
    paragraph.frame = NSRect(x: 20, y: 104, width: content.width - 40, height: 64)
    paragraph.autoresizingMask = [.width]
    root.addSubview(paragraph)

    let color = ColorView(frame: NSRect(x: 0, y: 180, width: content.width, height: max(content.height - 180, 10)))
    color.autoresizingMask = [.width, .height]
    color.wantsLayer = true
    color.layer?.backgroundColor = NSColor.systemRed.cgColor
    color.log = log
    let menu = NSMenu()
    for item in ["Alpha", "Beta", "Gamma"] {
      let entry = NSMenuItem(title: item, action: #selector(contextChosen(_:)), keyEquivalent: "")
      entry.target = self
      menu.addItem(entry)
    }
    color.menu = menu
    root.addSubview(color)
    colors[number] = color

    windows.append(window)
    counts[number] = 0
    // The colour of the moment: a window that opens after SIGUSR2 turned
    // the others starts turned as well.
    recolor(number)
    window.makeKeyAndOrderFront(nil)
    log.write("WINDOW id=\(number) title=\(title.replacingOccurrences(of: " ", with: "_"))")
    logFrame(of: window)
    return window
  }

  // MARK: Events

  @objc func countClicked(_ sender: NSButton) {
    let number = sender.tag
    counts[number, default: 0] += 1
    let count = counts[number, default: 0]
    labels[number]?.stringValue = "count: \(count)"
    // The colour flips with every click, so that a capture can see the click land.
    recolor(number)
    log.write("CLICK window=\(number) count=\(count)")
  }

  @objc func popupChanged(_ sender: NSPopUpButton) {
    log.write("POPUP window=\(sender.tag) item=\(sender.indexOfSelectedItem + 1)")
  }

  @objc func contextChosen(_ sender: NSMenuItem) {
    log.write("CONTEXT item=\(sender.title.lowercased())")
  }

  @objc func zoomMenuChosen(_ sender: NSMenuItem) {
    log.write("KEYMENU item=\(sender.title.lowercased().replacingOccurrences(of: " ", with: "_"))")
  }

  func controlTextDidChange(_ notification: Notification) {
    guard let field = notification.object as? NSTextField else { return }
    log.write("TEXT window=\(field.tag) value=\(field.stringValue)")
  }

  func windowDidResize(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    log.write("RESIZED window=\(window.windowNumber) w=\(Int(window.frame.width)) h=\(Int(window.frame.height))")
    logFrame(of: window)
  }

  func windowDidMove(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    logFrame(of: window)
  }

  /// Logs a window's frame in global display coordinates (origin top-left),
  /// which is what a gate compares against.
  func logFrame(of window: NSWindow) {
    let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
    let frame = window.frame
    // One decimal: a half-point shift must be visible to a gate.
    log.write(
      String(
        format: "FRAME window=%d x=%.1f y=%.1f w=%.1f h=%.1f", window.windowNumber, frame.minX, primaryHeight - frame.maxY,
        frame.width, frame.height))
  }

  func windowDidChangeScreen(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    log.write("SCREEN window=\(window.windowNumber) backing=\(window.backingScaleFactor)")
  }

  func windowWillClose(_ notification: Notification) {
    guard let window = notification.object as? NSWindow else { return }
    log.write("CLOSED window=\(window.windowNumber)")
  }

  // MARK: Menu

  func buildMenu() {
    let main = NSMenu()
    let appItem = NSMenuItem()
    let appMenu = NSMenu()
    appMenu.addItem(NSMenuItem(title: "Quit fixture", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    appItem.submenu = appMenu
    main.addItem(appItem)

    if options.ownsZoomKeys {
      // An app that zooms itself: the tool must leave these three keys alone.
      let viewItem = NSMenuItem()
      let viewMenu = NSMenu(title: "View")
      for (title, key) in [("Bigger", "+"), ("Smaller", "-"), ("Actual Size", "0")] {
        let item = NSMenuItem(title: title, action: #selector(zoomMenuChosen(_:)), keyEquivalent: key)
        item.target = self
        viewMenu.addItem(item)
      }
      viewItem.submenu = viewMenu
      main.addItem(viewItem)
    }
    NSApp.mainMenu = main
  }
}

let options = Options(Array(CommandLine.arguments.dropFirst()))
let application = NSApplication.shared
application.setActivationPolicy(.regular)
let delegate = FixtureDelegate(options: options)
application.delegate = delegate
application.run()
