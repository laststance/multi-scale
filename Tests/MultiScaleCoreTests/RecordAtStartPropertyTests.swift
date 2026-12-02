import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// A property of the record that the tool finds when it starts: whether it can be read or is out of reach with its
// volume, every window can get its real size back in the end. The walk takes the volume away and brings it back at any
// moment, also in the middle of an event, lets apps quit and come back with the size they saved, and stops and starts the
// tool. A tool that could not read its record says so, and is started again once the volume is back.

/// An app of the walk, with its one window. Nobody but the tool ever resizes the window.
private final class WalkedApp {
  let bundleID: String
  let name: String
  let realSize: CGSize
  var pid: Int32
  var window: WindowID
  /// The size the app saved when it quit; `nil` while its window is there.
  var saved: CGSize?
  /// Whether it runs and has not opened its window yet.
  var isOpening = false

  init(_ bundleID: String, _ name: String, pid: Int32, window: WindowID, realSize: CGSize) {
    self.bundleID = bundleID
    self.name = name
    self.pid = pid
    self.window = window
    self.realSize = realSize
  }

  var identity: AppIdentity { AppIdentity(pid: pid, bundleID: bundleID, name: name) }
}

/// Two apps that an earlier run of the tool zoomed or not, and a tool that starts on what that run left.
private final class RecordAtStartWalk {
  /// What the tool finds where its record is, when it starts.
  enum Record: CaseIterable {
    case outOfReach, damaged, readAsUsual
  }

  private struct NoPicture: Error {}

  let world = World()
  let apps = [
    WalkedApp("sh.brew.app", "Homebrew", pid: 100, window: 11, realSize: CGSize(width: 900, height: 632)),
    WalkedApp("com.example.notes", "Notes", pid: 200, window: 21, realSize: CGSize(width: 800, height: 600)),
  ]
  private(set) var engine: ZoomEngine!
  private(set) var events: [String] = []
  private var random: SequenceRandom
  private var nextPID: Int32 = 300
  private var nextWindow: WindowID = 1001

  /// - Parameter records: What the tool may find at its first start.
  init(seed: UInt64, on records: [Record]) {
    random = SequenceRandom(seed: seed, property: "walk over the record that a start finds")
    // The run before: some apps are zoomed, some quit then, and the tool ends without a word.
    for app in apps { open(app, size: app.realSize) }
    let earlier = world.makeEngine()
    for app in apps where !random.oneIn(3) {
      let step = random.pick([110, 125, 150])
      events.append("before: \(app.name) at \(step)%")
      _ = earlier.apply(.pid(app.pid), .percent(step))
    }
    for app in apps where random.oneIn(3) {
      quit(app)
      events.append("before: \(app.name) quits")
      // The tool can end before it hears of it.
      if random.coin() { _ = earlier.handle(.appTerminated(pid: app.pid)) }
    }
    if !random.oneIn(4) { displaysGo() }
    for app in apps where app.saved != nil && random.coin() {
      getNewNumbers(app)
      app.isOpening = random.coin()
      events.append("before: \(app.name) is back\(app.isOpening ? ", and opens its window later" : "")")
      if app.isOpening { world.apps.running.append(app.identity) } else { open(app, size: app.saved!) }
    }
    start(on: random.pick(records))
  }

  // MARK: What happens

  /// The tool starts, and does what the agent does then.
  private func start(on record: Record) {
    events.append("the tool starts: \(record)")
    // One change of the volume in the start's read at most. A volume that goes and comes back between two looks at its
    // folder that are microseconds apart cannot be told from one that was there.
    world.journal.beforeLoad = nil
    world.journal.afterLoad = nil
    switch record {
    case .outOfReach:
      world.journal.folderGone = true
      // The volume can come back while the start reads.
      switch random.below(6) {
      case 0: world.journal.beforeLoad = { [unowned self] in self.world.journal.folderGone = false }
      case 1: world.journal.afterLoad = { [unowned self] in self.world.journal.folderGone = false }
      default: break
      }
    case .damaged:
      world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
      world.journal.quarantinedTo = nil
    case .readAsUsual:
      // Or go away while it reads.
      switch random.below(8) {
      case 0: world.journal.beforeLoad = { [unowned self] in self.world.journal.folderGone = true }
      case 1: world.journal.afterLoad = { [unowned self] in self.world.journal.folderGone = true }
      default: break
      }
    }
    startUp()
  }

  /// What the agent does when it starts.
  private func startUp() {
    engine = world.makeEngine()
    world.journal.beforeLoad = nil
    world.journal.afterLoad = nil
    if !engine.currentJournal.outstanding.isEmpty { _ = engine.restoreAll(reason: .afterCrash) }
    if engine.startupFailure == nil, engine.currentJournal.outstanding.isEmpty { _ = engine.reapplyRemembered() }
  }

  /// Plays one random event, with the volume changing in the middle of it now and then.
  func playOneEvent() {
    switch random.below(8) {
    case 0: world.windows.beforeListing = { [unowned self] in self.volumeChangesOnce(at: "a listing") }
    case 1: world.windows.beforeMove = { [unowned self] in self.volumeChangesOnce(at: "a move") }
    case 2: world.journal.beforeLoad = { [unowned self] in self.volumeChangesOnce(at: "a read") }
    case 3: world.journal.afterLoad = { [unowned self] in self.volumeChangesOnce(at: "the end of a read") }
    case 4: world.presentation.beforeCover = { [unowned self] in self.volumeChangesOnce(at: "a cover") }
    default: break
    }
    let app = random.pick(apps)
    switch random.below(24) {
    case 0, 1, 2:
      // A zoom by hand of an app that shows no window says that every window it has is there: not played.
      guard app.saved == nil else { break }
      let step = random.pick([110, 125, 150])
      events.append("zoom \(app.name) to \(step)%")
      _ = engine.apply(.pid(app.pid), .percent(step))
    case 3:
      guard app.saved == nil else { break }
      events.append("reset \(app.name)")
      _ = engine.apply(.pid(app.pid), .reset)
    case 4:
      events.append("restore all")
      _ = engine.restoreAll(reason: .userRequest)
    case 5:
      events.append("try again")
      _ = engine.retryUnresolved()
    case 6, 7, 8: check()
    case 9:
      // The record of a window that is not seen by the end of the half minute is dropped, by design: every app answers
      // and has opened its window before it ends.
      world.windows.silentPIDs = []
      for opening in apps where opening.isOpening { opensItsWindow(opening) }
      check()
      events.append("half a minute passes")
      world.clock.advance(31)
      _ = engine.handle(.tick)
    case 10, 11: volumeChanges(nil)
    case 12:
      guard world.journal.loadError != nil else { break }
      events.append("the record is repaired")
      world.journal.loadError = nil
    case 13, 14:
      guard app.saved == nil else { break }
      quit(app)
      events.append("\(app.name) quits")
      _ = engine.handle(.appTerminated(pid: app.pid))
    case 15, 16: launch(app)
    case 17:
      events.append("\(app.name) is brought to the front")
      _ = engine.handle(.appActivated(pid: app.pid))
    case 18:
      events.append("the displays change and settle")
      _ = engine.handle(.displaysChanging)
      _ = engine.handle(.displaysSettled)
    case 19:
      world.journal.failSaves.toggle()
      events.append(world.journal.failSaves ? "the disk takes no write" : "the disk takes writes")
    case 20:
      world.pointer.running.toggle()
      events.append(world.pointer.running ? "the event tap is on" : "the event tap is off")
    case 21:
      if world.windows.silentPIDs.remove(app.pid) == nil { world.windows.silentPIDs.insert(app.pid) }
      events.append(world.windows.silentPIDs.contains(app.pid) ? "\(app.name) goes silent" : "\(app.name) answers")
    case 22:
      world.presentation.presentError = world.presentation.presentError == nil ? NoPicture() : nil
      events.append(world.presentation.presentError == nil ? "the picture comes" : "no picture comes")
    default:
      // A tool that ends beside a write it owes takes what it knew with it, by design: not played.
      guard engine.unwrittenRecordFailure() == nil else { break }
      if random.coin() {
        events.append("the tool quits")
        _ = engine.restoreAll(reason: .quit)
        _ = engine.writeJournalNow(tries: 1, pause: {})
      } else {
        events.append("the tool ends without a word")
      }
      displaysGo()
      start(on: .readAsUsual)
    }
    forgetTheMoment()
  }

  /// Everything works again: every app runs and shows its window, every app is zoomed and reset by hand, and every window is asked back.
  func letEverythingEnd() {
    world.journal.folderGone = false
    world.journal.loadError = nil
    world.journal.failSaves = false
    world.pointer.running = true
    world.windows.silentPIDs = []
    world.presentation.presentError = nil
    // Before or after the apps are back.
    let atOnce = random.coin()
    if atOnce { startAgainWhenTold() }
    for app in apps where app.isOpening { opensItsWindow(app) }
    check()
    for app in apps where app.saved != nil { launch(app, atOnce: true) }
    if !atOnce { startAgainWhenTold() }
    for _ in 0..<3 { check() }
    for app in apps {
      _ = engine.apply(.pid(app.pid), .percent(125))
      _ = engine.apply(.pid(app.pid), .reset)
    }
    _ = engine.restoreAll(reason: .userRequest)
    _ = engine.retryUnresolved()
  }

  /// A tool that could not read its record at its start says what to do once the volume is back: quit it and open it again.
  private func startAgainWhenTold() {
    guard engine.unreadableRecordFailure() != nil else { return }
    events.append("the tool quits, and is started again as it asks")
    _ = engine.restoreAll(reason: .quit)
    _ = engine.writeJournalNow(tries: 1, pause: {})
    displaysGo()
    startUp()
  }

  /// The windows that do not have their real size, in words.
  func smallerWindows() -> [String] {
    apps.compactMap { app in
      let size = world.windows.frame(of: app.window)?.size ?? .zero
      if abs(size.width - app.realSize.width) <= 1, abs(size.height - app.realSize.height) <= 1 { return nil }
      return "\(app.name) has \(Int(size.width)) by \(Int(size.height)) points, not \(Int(app.realSize.width)) by \(Int(app.realSize.height))"
    }
  }

  // MARK: Its parts

  private func check() {
    events.append("check")
    world.clock.advance(2)
    _ = engine.handle(.tick)
  }

  /// The volume goes away or comes back at a moment inside the event, and at no later one of that event.
  private func volumeChangesOnce(at moment: String) {
    forgetTheMoment()
    volumeChanges(moment)
  }

  private func forgetTheMoment() {
    world.windows.beforeListing = nil
    world.windows.beforeMove = nil
    world.journal.beforeLoad = nil
    world.journal.afterLoad = nil
    world.presentation.beforeCover = nil
  }

  private func volumeChanges(_ moment: String?) {
    world.journal.folderGone.toggle()
    let what = world.journal.folderGone ? "volume gone" : "volume back"
    events.append(moment.map { "\(what) at \($0)" } ?? what)
  }

  private func open(_ app: WalkedApp, size: CGSize) {
    world.launch(app.identity, window: app.window, frame: CGRect(origin: CGPoint(x: 120, y: 120), size: size))
    app.saved = nil
    app.isOpening = false
  }

  private func opensItsWindow(_ app: WalkedApp) {
    guard let saved = app.saved else { return }
    open(app, size: saved)
    events.append("\(app.name) opens its window")
    _ = engine.handle(.windowsChanged(pid: app.pid))
  }

  private func quit(_ app: WalkedApp) {
    app.saved = world.windows.frame(of: app.window)?.size
    world.windows.windowsByPID[app.pid] = []
    world.apps.running.removeAll { $0 == app.identity }
  }

  private func getNewNumbers(_ app: WalkedApp) {
    app.pid = nextPID
    app.window = nextWindow
    nextPID += 1
    nextWindow += 1
  }

  /// The app is launched again, with the size it saved, or opens the window of a launch that was told before.
  private func launch(_ app: WalkedApp, atOnce: Bool = false) {
    if app.isOpening { return opensItsWindow(app) }
    guard let saved = app.saved else { return }
    getNewNumbers(app)
    events.append("\(app.name) is launched")
    if atOnce || random.coin() {
      open(app, size: saved)
      _ = engine.handle(.appLaunched(app.identity))
    } else {
      app.isOpening = true
      world.apps.running.append(app.identity)
      _ = engine.handle(.appLaunched(app.identity))
    }
  }

  /// The displays of the levels go with the tool: macOS puts the windows on them on the screen, with the size they have.
  private func displaysGo() {
    for app in apps {
      guard let frame = world.windows.frame(of: app.window), frame.minX > 5000 else { continue }
      let moved = CGRect(origin: CGPoint(x: 100, y: 100), size: frame.size)
      world.windows.replace(WindowInfo(id: app.window, pid: app.pid, title: "Main", frame: moved))
    }
  }
}

@Suite("Properties of the record that a start finds")
struct RecordAtStartProperties {
  @Test("Every window can get its real size back in the end, whether the record could be read at the start or was out of reach")
  func everyWindowCanGetItsRealSizeBackWhateverTheStartFound() {
    // Arrange
    var violations = PropertyViolations()

    // Act
    for seed in PropertyKnobs.seeds where !violations.isFull {
      let walk = RecordAtStartWalk(seed: seed, on: [.outOfReach, .readAsUsual])
      for _ in 0..<14 { walk.playOneEvent() }
      walk.letEverythingEnd()
      let smaller = walk.smallerWindows()
      if !smaller.isEmpty { violations.add(seed: seed, what: smaller.joined(separator: "; "), events: walk.events) }
      violations.played()
    }

    // Assert
    violations.expectNone(
      invariant: "A window's real size is never lost, whether the record could be read at the start or was out of reach.",
      filter: "RecordAtStartProperties/everyWindowCanGetItsRealSizeBackWhateverTheStartFound")
  }
}
