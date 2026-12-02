import CoreGraphics
import CryptoKit
import Foundation
import Testing

@testable import MultiScaleApp
@testable import MultiScaleCore

/// The repository's root, found from this file's place in it.
private let repositoryRoot = URL(fileURLWithPath: #filePath)
  .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

/// A fresh folder for one test.
/// Takes a lock that was just let go, trying for up to a second.
///
/// Tests run side by side, and a program that another test starts holds a
/// copy of every descriptor of this process from its start until it becomes
/// that program, the lock with it. For that instant the lock is not free
/// although its holder let it go.
private func takeOnceFree(_ url: URL) throws -> FileLock? {
  for _ in 0..<100 {
    if let lock = try FileLock.take(url: url) { return lock }
    usleep(10_000)
  }
  return nil
}

private func temporaryFolder() -> URL {
  let url = FileManager.default.temporaryDirectory.appendingPathComponent("multi-scale-tests-\(UUID().uuidString)")
  try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

/// Adds one entry to the access list of a file or folder with `chmod +a`, as a
/// user would.
///
/// The tests of ``PathLayout/privateFolder(at:)`` use it for folders whose mode
/// keeps them to the user alone while their access list says more.
///
/// - Parameters:
///   - entry: The entry in `chmod`'s words, such as `everyone deny delete`.
///   - url: The file or folder that gets it.
/// - Throws: When `chmod` cannot be started, or refuses the entry.
private func addAccessEntry(_ entry: String, to url: URL) throws {
  let chmod = Process()
  chmod.executableURL = URL(fileURLWithPath: "/bin/chmod")
  chmod.arguments = ["+a", entry, url.path]
  try chmod.run()
  chmod.waitUntilExit()
  // A refused entry leaves the folder as it was, and the test would prove nothing.
  try #require(chmod.terminationStatus == 0, "chmod +a \(entry) was refused")
}

@Suite("Keeper and watchdog")
struct KeeperProtocolTests {
  @Test("Ten seconds without a heartbeat while armed means the agent hangs")
  func silenceWhileArmedIsOverdue() {
    // Arrange
    var watchdog = Watchdog()
    watchdog.arm(at: 100)
    watchdog.beat(at: 101)

    // Act
    let afterNineSeconds = watchdog.isOverdue(at: 110)
    let afterTenSeconds = watchdog.isOverdue(at: 111)

    // Assert
    #expect(afterNineSeconds == false)
    #expect(afterTenSeconds == true)
  }

  @Test("With nothing zoomed, silence is never a hang")
  func aDisarmedWatchdogIsNeverOverdue() {
    // Arrange
    var watchdog = Watchdog()
    watchdog.arm(at: 100)
    watchdog.disarm()

    // Act
    let overdue = watchdog.isOverdue(at: 1_000)

    // Assert
    #expect(overdue == false)
  }

  @Test("A heartbeat is sent only while the main thread, the engine and the event tap all work")
  func aHeartbeatNeedsEveryPartThatARestoreNeeds() {
    // Arrange
    let now: TimeInterval = 1_000

    // Act
    let healthy = HeartbeatRule.shouldBeat(now: now, mainAnsweredAt: 999, engineAnsweredAt: 998, tapEnabled: true)
    let mainSilent = HeartbeatRule.shouldBeat(now: now, mainAnsweredAt: 994, engineAnsweredAt: 999, tapEnabled: true)
    let engineSilent = HeartbeatRule.shouldBeat(now: now, mainAnsweredAt: 999, engineAnsweredAt: 994, tapEnabled: true)
    let tapDisabled = HeartbeatRule.shouldBeat(now: now, mainAnsweredAt: 999, engineAnsweredAt: 999, tapEnabled: false)

    // Assert
    #expect(healthy == true)
    #expect(mainSilent == false)
    #expect(engineSilent == false)
    #expect(tapDisabled == false)
  }

  @Test("Restore-only mode is told of a crash unless the agent said that it quit, with its record owed or with something left")
  func aQuitThatSaidSoIsNotACrash() {
    // Arrange: the agent's connection ended without a goodbye, with and without a word before it.
    let quits: [AgentEnd] = [.recordOwed, .somethingLeft]

    // Act
    let afterTheQuits = quits.map { KeeperPolicy.restoreReason(after: $0) }
    let afterACrash = KeeperPolicy.restoreReason(after: .unsaid)

    // Assert: the user who chose Quit is not told that the tool quit unexpectedly, and a crash is never passed over.
    #expect(afterTheQuits == ["--after-quit", "--after-quit"])
    #expect(afterACrash == "--after-crash")
  }

  @Test("Restore-only mode is started when the agent ends without goodbye while displays are held, or quits with its record owed, whatever is held")
  func anUncleanEndStartsARestore() {
    // Arrange: every way in which the agent can end.
    let ends: [AgentEnd] = [.unsaid, .goodbye, .recordOwed, .somethingLeft]

    // Act
    let whileADisplayIsHeld = ends.map { KeeperPolicy.shouldStartRestore(after: $0, heldDisplays: 1) }
    let withNothingHeld = ends.map { KeeperPolicy.shouldStartRestore(after: $0, heldDisplays: 0) }

    // Assert
    #expect(whileADisplayIsHeld == [true, false, true, true])
    #expect(withNothingHeld == [false, false, true, false])
  }

  @Test("A virtual display hangs from the first corner that has no hot-corner action")
  func theCornerAvoidsHotCorners() {
    // Arrange: on the owner's Mac the bottom-right corner puts the display to sleep.
    let ownersMac = HotCorners(bottomRight: true)

    // Act
    let corner = DisplayPlacement.corner(avoiding: ownersMac)
    let unconfigured = DisplayPlacement.corner(avoiding: HotCorners())
    let allTaken = DisplayPlacement.corner(avoiding: HotCorners(topLeft: true, topRight: true, bottomLeft: true, bottomRight: true))

    // Assert
    #expect(corner == .bottomLeft)
    #expect(unconfigured == .bottomRight)
    #expect(allTaken == .bottomRight)
  }

  @Test("Each virtual display hangs from its own free corner of the real display, never from another virtual one")
  func eachDisplayTakesItsOwnCorner() {
    // Arrange: the owner's Mac, where the bottom-right corner is a hot corner.
    let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let size = CGSize(width: 1382, height: 897)
    let hot = HotCorners(bottomRight: true)

    // Act
    let first = DisplayPlacement.freeOrigins(for: size, home: main, realDisplays: [main], heldVirtual: [], avoiding: hot)
    let second = DisplayPlacement.freeOrigins(
      for: size, home: main, realDisplays: [main], heldVirtual: [CGRect(origin: first[0], size: size)], avoiding: hot)

    // Assert
    #expect(first == [CGPoint(x: -1382, y: 1117), CGPoint(x: 1728, y: -897), CGPoint(x: -1382, y: -897)])
    #expect(second == [CGPoint(x: 1728, y: -897), CGPoint(x: -1382, y: -897)])
  }

  @Test("A corner where the new display would lie along another real display's edge is not used")
  func cornersBesideAnotherDisplayAreSkipped() {
    // Arrange: an external display to the right of the built-in one.
    let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let external = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
    let size = CGSize(width: 1382, height: 897)

    // Act
    let origins = DisplayPlacement.freeOrigins(for: size, home: main, realDisplays: [main, external], heldVirtual: [], avoiding: HotCorners())

    // Assert
    #expect(
      origins == [
        CGPoint(x: 1728, y: 1117), CGPoint(x: -1382, y: 1117), CGPoint(x: -1382, y: -897), CGPoint(x: 3648, y: 1080),
        CGPoint(x: 3648, y: -897),
      ])
  }

  @Test("A level of a larger display is not put at a corner from which it would reach over another display")
  func aSlotIsAskedAgainForALargerLevel() {
    // Arrange: three displays side by side. The slots were made for the first one, whose largest level is 1571 by 1065.
    // The largest level of the third display is 2327 by 1349.
    let first = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let second = CGRect(x: 1728, y: 0, width: 1920, height: 1080)
    let third = CGRect(x: 3648, y: 0, width: 2560, height: 1440)
    let reals = [first, second, third]
    let own = CGSize(width: 1571, height: 1065)
    let larger = CGSize(width: 2327, height: 1349)

    // Act: the slot at the first display's bottom-right corner, and the one at the third display's.
    let ownLevelAtFirst = DisplayPlacement.hasRoom(for: own, at: .bottomRight, of: first, realDisplays: reals)
    let largerLevelAtFirst = DisplayPlacement.hasRoom(for: larger, at: .bottomRight, of: first, realDisplays: reals)
    let largerLevelAtThird = DisplayPlacement.hasRoom(for: larger, at: .bottomRight, of: third, realDisplays: reals)

    // Assert: from (1728, 1117) the larger level would reach to x 4055, over the third display, which starts at 3648.
    #expect(ownLevelAtFirst == true)
    #expect(largerLevelAtFirst == false)
    #expect(largerLevelAtThird == true)
  }

  @Test("When every corner is taken there is no place for one more display")
  func noCornerLeft() {
    // Arrange
    let main = CGRect(x: 0, y: 0, width: 1728, height: 1117)
    let size = CGSize(width: 1382, height: 897)
    let held = ScreenCorner.allCases.map { CGRect(origin: DisplayPlacement.origin(for: size, at: $0, of: main), size: size) }

    // Act
    let origins = DisplayPlacement.freeOrigins(for: size, home: main, realDisplays: [main], heldVirtual: held, avoiding: HotCorners())

    // Assert
    #expect(origins.isEmpty)
  }

  @Test("After a crash the keeper of an installed app starts that app, through Launch Services")
  func theKeeperOfAnAppStartsThatApp() {
    // Arrange
    let keeper = "/Users/someone/Applications/multi-scale.app/Contents/MacOS/multi-scale-keeper"

    // Act
    let target = RestoreTarget.beside(keeperAt: keeper)

    // Assert: macOS checks the app itself before its permissions apply.
    #expect(target == .bundle("/Users/someone/Applications/multi-scale.app"))
  }

  @Test("After a crash the keeper of a development build starts the tool beside it, also from a folder that only looks like an app")
  func theKeeperOfADevelopmentBuildStartsItsSibling() {
    // Arrange
    let build = "/Users/someone/src/multi-scale/.build/arm64-apple-macosx/debug/multi-scale-keeper"
    let lookAlike = "/Users/someone/tools.app/bin/multi-scale-keeper"

    // Act
    let fromTheBuild = RestoreTarget.beside(keeperAt: build)
    let fromTheLookAlike = RestoreTarget.beside(keeperAt: lookAlike)

    // Assert
    #expect(fromTheBuild == .executable("/Users/someone/src/multi-scale/.build/arm64-apple-macosx/debug/multi-scale"))
    #expect(fromTheLookAlike == .executable("/Users/someone/tools.app/bin/multi-scale"))
  }

  @Test("A hello cannot name a program for the keeper to start: it carries none, and one that is sent anyway is not read")
  func aHelloNamesNoProgram() throws {
    // Arrange: what an agent sends, and what a process that wants its own program started could send.
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let withAProgram = #"{"hello":{"pid":4242,"restore":{"executablePath":"/Users/someone/Downloads/other"},"role":"agent"}}"#

    // Act
    let sent = String(decoding: try encoder.encode(KeeperRequest.hello(role: .agent, pid: 4242)), as: UTF8.self)
    let read = try JSONDecoder().decode(KeeperRequest.self, from: Data(withAProgram.utf8))

    // Assert: a program the keeper started would run under the tool's Accessibility and Screen Recording.
    #expect(sent == #"{"hello":{"pid":4242,"role":"agent"}}"#)
    #expect(read == .hello(role: .agent, pid: 4242))
  }

  @Test("A request to the keeper survives the trip through one line of JSON")
  func requestsRoundTripAsJSON() throws {
    // Arrange
    let request = KeeperRequest.createDisplay(
      DisplaySpec(width: 1382, height: 897, refreshRate: 120, originX: -1382, originY: 1117, serial: 1125, name: "multi-scale 125%"))

    // Act
    let line = try JSONEncoder().encode(request)
    let decoded = try JSONDecoder().decode(KeeperRequest.self, from: line)

    // Assert
    #expect(decoded == request)
    #expect(!line.contains(0x0A))
  }

  @Test("The keeper refuses an agent whose claimed process number is not the process on its connection")
  func theKeeperRefusesAClaimedNumberThatIsNotThePeer() {
    // Arrange: the kernel says process 5555 is on the connection, or cannot say.
    let claimed: Int32 = 4242

    // Act
    let another = KeeperPolicy.agentHelloProblem(peer: 5555, claimed: claimed)
    let unknown = KeeperPolicy.agentHelloProblem(peer: nil, claimed: claimed)
    let itself = KeeperPolicy.agentHelloProblem(peer: 4242, claimed: claimed)

    // Assert: the watchdog would otherwise end a process a message chose.
    #expect(another == "the process number 4242 is not the process on this connection")
    #expect(unknown == "the process number 4242 is not the process on this connection")
    #expect(itself == nil)
  }

  @Test("The end of an agent's older connection changes nothing once the agent has connected again")
  func anOlderConnectionOfTheAgentNoLongerCounts() {
    // Arrange: the agent lost its connection and opened a second one.
    var agents = AgentConnections()
    let first = agents.register()
    let second = agents.register()

    // Act
    let olderIsTheAgent = agents.isCurrent(first)
    let newestIsTheAgent = agents.isCurrent(second)
    let strangerIsTheAgent = agents.isCurrent(nil)

    // Assert: only the end of the newest one starts restore-only mode.
    #expect(first == 1)
    #expect(second == 2)
    #expect(olderIsTheAgent == false)
    #expect(newestIsTheAgent == true)
    #expect(strangerIsTheAgent == false)
  }

  @Test("Only the agent's own connection can switch the watch over the agent on or off")
  func theWatchListensToTheAgentOnly() {
    // Arrange: the agent on its second connection, its first connection, and restore-only mode.
    var agents = AgentConnections()
    _ = agents.register()
    _ = agents.register()
    let agent = KeeperPeer(greeted: true, agentConnection: 2)
    let olderConnection = KeeperPeer(greeted: true, agentConnection: 1)
    let restoreOnly = KeeperPeer(greeted: true, agentConnection: nil)
    let watchRequests: [KeeperRequest] = [.arm, .heartbeat, .disarm, .goodbye, .quitWithRecordOwed, .quitWithSomethingLeft]

    // Act
    let fromTheAgent = watchRequests.map { KeeperPolicy.refusal(of: $0, from: agent, agents: agents) }
    let fromItsOlderConnection = watchRequests.map { KeeperPolicy.refusal(of: $0, from: olderConnection, agents: agents) }
    let fromRestoreOnly = watchRequests.map { KeeperPolicy.refusal(of: $0, from: restoreOnly, agents: agents) }

    // Assert: a goodbye from anybody else would make the agent's crash look like a clean end.
    let refusal = "only the agent's own connection can change the watch over the agent"
    #expect(fromTheAgent == [nil, nil, nil, nil, nil, nil])
    #expect(fromItsOlderConnection == [refusal, refusal, refusal, refusal, refusal, refusal])
    #expect(fromRestoreOnly == [refusal, refusal, refusal, refusal, refusal, refusal])
  }

  @Test("A second hello on a connection is refused, so an outdated connection cannot make itself the agent's own again")
  func oneHelloForEachConnection() {
    // Arrange: the agent opened a new connection, and its old one is still open.
    var agents = AgentConnections()
    let older = KeeperPeer(greeted: true, agentConnection: agents.register())
    _ = agents.register()
    let hello = KeeperRequest.hello(role: .agent, pid: 4242)

    // Act
    let again = KeeperPolicy.refusal(of: hello, from: older, agents: agents)
    let onAFreshConnection = KeeperPolicy.refusal(of: hello, from: KeeperPeer(), agents: agents)

    // Assert
    #expect(again == "this connection has said hello already")
    #expect(onAFreshConnection == nil)
  }

  @Test("An unlock that is told after the screen was locked again does not bring zoom back behind the locked screen")
  func aLateUnlockDoesNotEndANewLock() {
    // Arrange: the screen is locked.
    var pauses = SessionPauses()
    pauses.began(.lockedScreen)

    // Act: the word of an earlier unlock arrives, and the screen itself says "locked".
    let back = pauses.ended(.lockedScreen, screenIsLocked: true)

    // Assert
    #expect(back == false)
    #expect(pauses.waitsForUnlock == true)
  }

  @Test("When the session gives no answer about the screen, a lock that is known stays, and the word of an unlock still counts")
  func noAnswerAboutTheScreenChangesNothing() {
    // Arrange: the Mac sleeps behind a locked screen.
    var pauses = SessionPauses()
    pauses.began(.lockedScreen)
    pauses.began(.sleep)

    // Act: the wake, with no answer from the session; then the unlock is told, still without an answer.
    let afterTheWake = pauses.ended(.sleep, screenIsLocked: nil)
    let afterTheUnlock = pauses.ended(.lockedScreen, screenIsLocked: nil)

    // Assert: a missing answer is not "the screen is open".
    #expect(afterTheWake == false)
    #expect(afterTheUnlock == true)
  }

  @Test("A connection that has not said hello gets no display, and a hello is always heard")
  func aConnectionMustSayHelloFirst() {
    // Arrange
    let agents = AgentConnections()
    let stranger = KeeperPeer()
    let restoreOnly = KeeperPeer(greeted: true, agentConnection: nil)
    let hello = KeeperRequest.hello(role: .restore, pid: 4242)

    // Act
    let removeAsStranger = KeeperPolicy.refusal(of: .removeAllDisplays, from: stranger, agents: agents)
    let listAsStranger = KeeperPolicy.refusal(of: .listDisplays, from: stranger, agents: agents)
    let helloAsStranger = KeeperPolicy.refusal(of: hello, from: stranger, agents: agents)
    let removeAfterHello = KeeperPolicy.refusal(of: .removeAllDisplays, from: restoreOnly, agents: agents)

    // Assert
    #expect(removeAsStranger == "this connection has not said hello")
    #expect(listAsStranger == "this connection has not said hello")
    #expect(helloAsStranger == nil)
    #expect(removeAfterHello == nil)
  }

  @Test("The doctor report gives no number of displays when macOS gave no list, and does not call a corner free when none is")
  func theDoctorSaysWhatItDoesNotKnow() {
    // Arrange: a Mac with one display of its own and three of the tool's, whose slots hang from the bottom right.
    let main = "1728x1117"
    let corner = "bottomRight"

    // Act
    let counted = Strings.Doctor.displays(real: 1, virtual: 3, main: main)
    let notListed = Strings.Doctor.displaysNotListed(main: main)
    let free = Strings.Doctor.cornerWithoutAction(corner)
    let noneFree = Strings.Doctor.cornerAlthoughAllHaveActions(corner)

    // Assert
    #expect(counted == "1 real (main 1728x1117), 3 virtual")
    #expect(notListed == "macOS did not list the displays (main 1728x1117)")
    #expect(free == "bottomRight, the first without a hot-corner action")
    #expect(noneFree == "bottomRight, although every corner has a hot-corner action")
  }

  @Test("The doctor names the same way out as the refused zoom when the event tap is off although Accessibility is granted")
  func theDoctorAndTheRefusedZoomAgree() {
    // Arrange / Act: the event tap is off in both reports; Accessibility is granted in the first only.
    let granted = DoctorCheck.eventTap(isOn: false, accessibilityGranted: true)
    let notGranted = DoctorCheck.eventTap(isOn: false, accessibilityGranted: false)
    let running = DoctorCheck.eventTap(isOn: true, accessibilityGranted: true)

    // Assert: MS1003 with the refusal's own fix, not "grant Accessibility" beside a grant that is there.
    #expect(granted.ok == false)
    #expect(granted.code == "MS1003")
    #expect(granted.detail == "off, although Accessibility is granted")
    #expect(
      granted.fix
        == "run `multi-scale quit`, then `open -a multi-scale`, and zoom again; if `multi-scale doctor` still shows the event tap as off, run "
        + "`tccutil reset Accessibility io.laststance.multi-scale` and enable multi-scale again")
    #expect(notGranted.code == "MS1001")
    #expect(notGranted.fix == "grant Accessibility, then restart multi-scale")
    #expect(running.ok == true)
    #expect(running.detail == "on")
  }

  @Test("An unexpected failure names the log its fix asks for, and no other failure does")
  func anUnexpectedFailureNamesTheLog() {
    // Arrange: MS9001 without a log of its own, MS9001 that names one, and a refused zoom.
    let unexpected = MSFailure(.unexpected, what: "unexpected failure: the app could not be started")
    let withItsOwnLog = MSFailure(.unexpected, what: "unexpected failure: the record could not be written", logPath: "/tmp/state/logs/agent.log")
    let refused = MSFailure(.windowInFullScreen, what: "zoom Homebrew (sh.brew.app) refused: its window is in full screen")

    // Act
    let completed = [unexpected, withItsOwnLog, refused].map {
      $0.completed(context: "multi-scale 0.1.0, macOS 27.2.1", logPath: "/Users/someone/Library/Logs/multi-scale/agent.log")
    }

    // Assert
    #expect(completed.map(\.logPath) == ["/Users/someone/Library/Logs/multi-scale/agent.log", "/tmp/state/logs/agent.log", nil])
    #expect(completed.map(\.context) == Array(repeating: "multi-scale 0.1.0, macOS 27.2.1", count: 3))
    #expect(completed[0].terminalLines(home: "/Users/someone").last == "  log: ~/Library/Logs/multi-scale/agent.log")
  }

  @Test("A restore's result has a second place outside the state folder, one for each command that asks")
  func aRestoreResultHasAPlaceOutsideTheStateFolder() {
    // Arrange: a state folder that takes no file is the case in which the result cannot be left in it either.
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/multi-scale-state"))
    let usersOwn = URL(fileURLWithPath: "/private/var/folders/xy/someone/T", isDirectory: true)

    // Act
    let one = layout.restoreResultFallbackURL(askedBy: RestoreAsker("4711")!, in: usersOwn)
    let other = layout.restoreResultFallbackURL(askedBy: RestoreAsker("4712")!, in: usersOwn)

    // Assert: one file for each asker, in the user's own temporary folder.
    #expect(one?.path == "/private/var/folders/xy/someone/T/multi-scale-restore-result-4711.json")
    #expect(other?.path == "/private/var/folders/xy/someone/T/multi-scale-restore-result-4712.json")
  }

  @Test("Without a folder of the user's own, a restore's result has no trusted second place")
  func aRestoreResultIsNeverReadFromASharedFolder() {
    // Arrange: the system gives no temporary folder for this user (a process in a sandbox).
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/multi-scale-state"))

    // Act
    let secondPlace = layout.restoreResultFallbackURL(askedBy: RestoreAsker("4711")!, in: nil)

    // Assert: no untrusted state-folder file is taken as the command's answer.
    #expect(secondPlace == nil)
  }

  @Test("A folder that other users can write to or look into is not taken for the user's own")
  func onlyAFolderOfTheUsersOwnIsPrivate() throws {
    // Arrange: a folder open to everybody, one that others can only look into, one that only its group can look
    // into, one that only others can look into, one where others can add files without listing them, one for the
    // user alone, a link to that one, a file that only the user can read and write, and a path with nothing at it.
    // The link and the user's own folder are asked for once more with a slash at the end, as the system names
    // the user's temporary folder.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("ms-private-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    let modes: [(name: String, mode: Int)] = [
      ("open", 0o777), ("readable", 0o755), ("group", 0o750), ("others", 0o705), ("drop-box", 0o733), ("own", 0o700),
    ]
    for (name, mode) in modes {
      let folder = base.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: folder.path)
    }
    try FileManager.default.createSymbolicLink(at: base.appendingPathComponent("link"), withDestinationURL: base.appendingPathComponent("own"))
    try Data("x".utf8).write(to: base.appendingPathComponent("file"))
    // The file's mode is the user's alone, as a folder's would have to be: only its kind keeps it out.
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: base.appendingPathComponent("file").path)

    // Act
    let paths =
      ["open", "readable", "group", "others", "drop-box", "own", "link", "file", "missing"].map { base.appendingPathComponent($0).path }
      + [base.appendingPathComponent("link").path + "/", base.appendingPathComponent("own").path + "/"]
    let taken = paths.map { PathLayout.privateFolder(at: $0)?.lastPathComponent }

    // Assert: the user's own folder alone, with or without a slash at the end; never the link.
    #expect(taken == [nil, nil, nil, nil, nil, "own", nil, nil, nil, nil, "own"])
  }

  @Test("A state folder whose access list names only its owner can still be locked")
  func aStateFolderWhoseAccessListNamesOnlyItsOwnerCanBeLocked() throws {
    // Arrange: a private folder carries an explicit allow entry for the same user, as a restored backup can.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
    try addAccessEntry("\(NSUserName()) allow list,search,add_file", to: state)

    // Act
    let lock = try FileLock.take(url: state.appendingPathComponent("agent.lock"))

    // Assert: the entry grants this owner nothing another principal can use.
    #expect(lock != nil)
  }

  @Test("A state folder whose access list lets everyone write cannot be locked")
  func aStateFolderWhoseAccessListLetsEveryoneWriteCannotBeLocked() throws {
    // Arrange: the mode is private, but the access list opens mutation to every local account.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
    try addAccessEntry("everyone allow list,search,add_file", to: state)

    // Act
    let result = Result { try FileLock.take(url: state.appendingPathComponent("agent.lock")) }

    // Assert
    #expect(throws: (any Error).self) { try result.get() }
  }

  // Value (row guarded-then-opened): protects=a folder whose list denies one thing, then lets everybody add files, is not taken
  // for the user's own; fails_when=the check judges the first entry alone, or stops at an entry that denies, and never reads the
  // entry after it that allows; why_new=every folder of this test had one entry, and a check of the first entry alone passed both
  // rows; seam=none; no_claim=inherited entries, an entry that names the owner, a list or an entry that cannot be read
  @Test("A folder that its access list opens to other users is not taken for the user's own")
  func aFolderThatItsAccessListOpensIsNotPrivate() throws {
    // Arrange: three folders that their mode keeps to the user alone. One gets an entry that lets everybody
    // list it and add files to it, one an entry that only keeps everybody from adding folders, and one both, the
    // entry that allows added first: `chmod +a` puts an entry that denies before every entry that allows, so in
    // that folder's list the entry that opens it comes second.
    let base = FileManager.default.temporaryDirectory.appendingPathComponent("ms-access-\(UUID().uuidString)")
    defer { try? FileManager.default.removeItem(at: base) }
    for name in ["opened", "guarded", "guarded-then-opened"] {
      let folder = base.appendingPathComponent(name)
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
    }
    try addAccessEntry("everyone allow list,search,add_file", to: base.appendingPathComponent("opened"))
    try addAccessEntry("everyone deny add_subdirectory", to: base.appendingPathComponent("guarded"))
    try addAccessEntry("everyone allow list,search,add_file", to: base.appendingPathComponent("guarded-then-opened"))
    try addAccessEntry("everyone deny add_subdirectory", to: base.appendingPathComponent("guarded-then-opened"))

    // Act
    let taken = ["opened", "guarded", "guarded-then-opened"].map {
      PathLayout.privateFolder(at: base.appendingPathComponent($0).path)?.lastPathComponent
    }

    // Assert: an entry that allows opens the folder, also behind one that denies; entries that only deny leave it the user's own.
    #expect(taken == [nil, "guarded", nil])
  }

  // Value: protects=on a Mac as it comes, a restore's result keeps its second place, the user's temporary folder that macOS names;
  // fails_when=a check of privateFolder, the access list's above all, turns down that folder as confstr names it, slash at its end;
  // why_new=no test asked userTemporaryDirectory, and each privateFolder row is a folder a test made, named without a slash at its end;
  // seam=none; no_claim=a Mac whose administrator gave that folder an entry that allows, a process in a sandbox, that run and command ask one folder
  @Test("The folder macOS keeps for the user's temporary files is taken for the user's own, so a restore's result keeps its second place")
  func theSystemsTemporaryFolderIsTheUsersOwn() {
    // Arrange: the folder as the system names it, through the link /var and with a slash at its end. On a Mac as it
    // comes, its mode keeps it to the user alone and it has no access list.
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/multi-scale-state"))

    // Act
    let secondPlace = layout.restoreResultFallbackURL(askedBy: RestoreAsker("4711")!)

    // Assert: the asker's file in that folder, which macOS names T, and not the state folder's own file once more.
    #expect(secondPlace?.lastPathComponent == "multi-scale-restore-result-4711.json")
    #expect(secondPlace?.deletingLastPathComponent().lastPathComponent == "T")
  }

  @Test("The answer of a quit whose record could not be written names the file and what the system said")
  func theQuitsAnswerNamesTheFileAndTheCause() {
    // Arrange / Act
    let file = "/Users/someone/Library/Application Support/multi-scale/journal.json"
    let named = Strings.Failures.journalNotWrittenAtQuit(path: file, cause: "No space left on device")
    let withoutACause = Strings.Failures.journalNotWrittenAtQuit(path: "/tmp/state/journal.json", cause: nil)

    // Assert
    #expect(
      named
        == "the record of moved windows (/Users/someone/Library/Application Support/multi-scale/journal.json) could not be written "
        + "before multi-scale quit: No space left on device")
    #expect(withoutACause == "the record of moved windows (/tmp/state/journal.json) could not be written before multi-scale quit")
  }

  @Test("A restore that fails after a quit the user chose is not told as an unexpected end")
  func aFailedRestoreAfterAQuitIsNotToldAsACrash() {
    // Arrange / Act: the first line of the notice, for the run after a crash and for any other run.
    let afterACrash = Strings.Notices.restoreFailed(afterCrash: true)
    let afterAQuit = Strings.Notices.restoreFailed(afterCrash: false)

    // Assert
    #expect(afterACrash == "multi-scale ended unexpectedly and could not put your windows back.")
    #expect(afterAQuit == "multi-scale could not put your windows back.")
  }

  @Test("With a hot-corner action at every corner, the corner that is used is not reported as a free one")
  func noCornerIsCalledFreeWhenNoneIs() {
    // Arrange
    let everyCorner = HotCorners(topLeft: true, topRight: true, bottomLeft: true, bottomRight: true)
    let oneLeft = HotCorners(topLeft: true, topRight: true, bottomRight: true)

    // Act
    let corner = DisplayPlacement.corner(avoiding: everyCorner)
    let noneFree = DisplayPlacement.hasNoFreeCorner(avoiding: everyCorner)
    let oneFree = DisplayPlacement.hasNoFreeCorner(avoiding: oneLeft)

    // Assert: the first of the order is used, and the report can say that it has an action too.
    #expect(corner == .bottomRight)
    #expect(noneFree == true)
    #expect(oneFree == false)
  }

  @Test("A connection that never says hello is closed five seconds after it opened, however many refused requests it sends")
  func aConnectionWithoutAHelloHasFiveSecondsInAll() {
    // Arrange: a client that sends a request every four seconds and is refused each time.
    let stranger = KeeperPeer(greeted: false)

    // Act
    let atTheStart = KeeperPolicy.messageLimit(for: stranger, openFor: 0)
    let afterFourSeconds = KeeperPolicy.messageLimit(for: stranger, openFor: 4)
    let afterEightSeconds = KeeperPolicy.messageLimit(for: stranger, openFor: 8)
    let greeted = KeeperPolicy.messageLimit(for: KeeperPeer(greeted: true), openFor: 8)

    // Assert: one second is left for the second request, and none for a third.
    #expect(atTheStart == 5)
    #expect(afterFourSeconds == 1)
    #expect(afterEightSeconds == 0)
    #expect(greeted == nil)
  }

  @Test("A connection of the agent's that a newer one replaced can no longer make or remove displays")
  func anOutdatedAgentConnectionGetsNoDisplay() {
    // Arrange: the agent lost its connection and opened a new one.
    var agents = AgentConnections()
    let older = KeeperPeer(greeted: true, agentConnection: agents.register())
    let newest = KeeperPeer(greeted: true, agentConnection: agents.register())
    let restoreOnly = KeeperPeer(greeted: true, agentConnection: nil)

    // Act
    let onTheOlderOne = KeeperPolicy.refusal(of: .removeAllDisplays, from: older, agents: agents)
    let onTheNewest = KeeperPolicy.refusal(of: .removeAllDisplays, from: newest, agents: agents)
    let fromRestoreOnly = KeeperPolicy.refusal(of: .removeAllDisplays, from: restoreOnly, agents: agents)

    // Assert
    #expect(onTheOlderOne == "a newer connection of the agent's has replaced this one")
    #expect(onTheNewest == nil)
    #expect(fromRestoreOnly == nil)
  }

  @Test("A display that is asked for with a largest size below its size is refused before the keeper tries to make it")
  func aDisplayLargerThanItsLimitIsRefused() throws {
    // Arrange: a request as it arrives over the socket, which does not pass through the initializer.
    let text =
      #"{"width":800,"height":600,"refreshRate":60,"originX":0,"originY":0,"serial":1,"name":"level","maxWidth":640,"maxHeight":600}"#
    let spec = try JSONDecoder().decode(DisplaySpec.self, from: Data(text.utf8))

    // Act
    let problem = KeeperPolicy.problem(with: .createDisplay(spec))

    // Assert
    #expect(problem == "a display of 800x600 points (at most 640x600) cannot be made")
  }

  @Test("A screen lock whose end nobody announces is still waited for, so that the screen itself can be asked")
  func aLockIsWaitedForUntilTheScreenIsOpen() {
    // Arrange: the Mac wakes behind a locked screen, and the word of the lock never came.
    var pauses = SessionPauses()
    pauses.began(.sleep)

    // Act
    let whileAsleep = pauses.waitsForUnlock
    _ = pauses.ended(.sleep, screenIsLocked: true)
    let afterTheWake = pauses.waitsForUnlock
    // The unlock is never told: the observer asks the screen, finds it open and ends the reason itself.
    let back = pauses.ended(.lockedScreen, screenIsLocked: false)
    let afterwards = pauses.waitsForUnlock

    // Assert
    #expect(whileAsleep == false)
    #expect(afterTheWake == true)
    #expect(back == true)
    #expect(afterwards == false)
  }

  @Test("A Mac that wakes with its screen still locked is not back with its user")
  func aWakeBehindALockedScreenIsNoReturn() {
    // Arrange: the screen is locked, then the Mac sleeps.
    var pauses = SessionPauses()
    pauses.began(.lockedScreen)
    pauses.began(.sleep)

    // Act: it wakes, and later the screen is unlocked. A second unlock is told as well.
    let afterTheWake = pauses.ended(.sleep)
    let stillAway = pauses.isPaused
    let afterTheUnlock = pauses.ended(.lockedScreen)
    let aSecondUnlock = pauses.ended(.lockedScreen)

    // Assert
    #expect(afterTheWake == false)
    #expect(stillAway == true)
    #expect(afterTheUnlock == true)
    #expect(aSecondUnlock == false)
  }

  @Test("A Mac that wakes behind a locked screen stays paused, also when nobody has told of the lock yet")
  func aWakeAsksTheScreenItself() {
    // Arrange: the Mac sleeps. The screen is locked while it sleeps, and the word of that has not come.
    var pauses = SessionPauses()
    pauses.began(.sleep)

    // Act: the wake, with the screen locked; then the unlock is told.
    let afterTheWake = pauses.ended(.sleep, screenIsLocked: true)
    let afterTheUnlock = pauses.ended(.lockedScreen, screenIsLocked: false)
    // And a session whose unlock was never told: the next end of a reason finds the screen open.
    var lost = SessionPauses()
    lost.began(.lockedScreen)
    lost.began(.sleep)
    let withALostUnlock = lost.ended(.sleep, screenIsLocked: false)
    // Nothing was paused: an "ended" out of nowhere brings nothing back.
    var idle = SessionPauses()
    let outOfNowhere = idle.ended(.sleep, screenIsLocked: false)

    // Assert
    #expect(afterTheWake == false)
    #expect(afterTheUnlock == true)
    #expect(withALostUnlock == true)
    #expect(outOfNowhere == false)
  }

  @Test("A start of the restore that did not work is tried again twice, and not once an agent is back or no display is left")
  func aFailedStartOfTheRestoreIsTriedAgain() {
    // Act: the first, second and third try failed while the keeper holds four displays and no agent is connected;
    // then the first try failed and an agent connected, and the first try failed and the displays are gone.
    let afterEachTry = [1, 2, 3].map { KeeperPolicy.restoreStartIsTriedAgain(after: $0, agentConnected: false, heldDisplays: 4, end: .unsaid) }
    let withAnAgent = KeeperPolicy.restoreStartIsTriedAgain(after: 1, agentConnected: true, heldDisplays: 4, end: .unsaid)
    let withoutDisplays = KeeperPolicy.restoreStartIsTriedAgain(after: 1, agentConnected: false, heldDisplays: 0, end: .unsaid)
    let withoutDisplaysForTheRecord = KeeperPolicy.restoreStartIsTriedAgain(after: 1, agentConnected: false, heldDisplays: 0, end: .recordOwed)

    // Assert
    #expect(afterEachTry == [true, true, false])
    #expect(withAnAgent == false)
    #expect(withoutDisplays == false)
    #expect(withoutDisplaysForTheRecord == true)
  }

  @Test("A display request that took twelve seconds does not end the agent: an answered request on the agent's connection counts as a heartbeat")
  func anAnsweredRequestOfTheAgentIsASignOfLife() {
    // Arrange: the agent on its newest connection, on an older one, and restore-only mode.
    var agents = AgentConnections()
    let old = KeeperPeer(greeted: true, agentConnection: agents.register())
    let agent = KeeperPeer(greeted: true, agentConnection: agents.register())
    let restoreOnly = KeeperPeer(greeted: true, agentConnection: nil)
    var watched = Watchdog()
    var unwatched = Watchdog()
    watched.arm(at: 0)
    unwatched.arm(at: 0)

    // Act: the request is answered at second 12, and the watch is looked at half a second later.
    let counts = [agent, old, restoreOnly].map { KeeperPolicy.answeredRequestIsASignOfLife(from: $0, agents: agents) }
    watched.beat(at: 12)

    // Assert
    #expect(counts == [true, false, false])
    #expect(watched.isOverdue(at: 12.5) == false)
    #expect(unwatched.isOverdue(at: 12.5) == true)
  }
}

@Suite("Command line")
struct CommandLineTests {
  @Test("With no argument the tool starts the menu bar agent")
  func noArgumentStartsTheAgent() {
    // Arrange
    let arguments: [String] = []

    // Act
    let command = try? CLI.parse(arguments).get()

    // Assert
    #expect(command == .agent(foreground: false, verbose: false))
  }

  @Test("zoom takes an app and an action, and --json may come anywhere")
  func zoomIsParsed() {
    // Arrange
    let arguments = ["zoom", "--json", "sh.brew.app", "125"]

    // Act
    let command = try? CLI.parse(arguments).get()

    // Assert
    #expect(command == .zoom(app: "sh.brew.app", action: "125", json: true))
  }

  @Test("zoom without an action is a usage error whose last line is the fix")
  func aMissingArgumentIsAUsageError() {
    // Arrange
    let arguments = ["zoom", "frontmost"]

    // Act
    let result = CLI.parse(arguments)

    // Assert
    guard case .failure(let error) = result else {
      Issue.record("expected a usage error")
      return
    }
    #expect(
      error.terminalLines() == [
        "multi-scale: zoom needs an app and an action (MS2000)",
        "  fix: run `multi-scale zoom frontmost in`, or `multi-scale zoom --help`",
        "  docs: https://github.com/laststance/multi-scale/blob/main/docs/errors.md#ms2000",
      ])
    #expect(UsageError.exitCode == 2)
  }

  @Test("An unknown option is refused with the code MS2000, the fix and the link to the code's entry")
  func anUnknownOptionCarriesItsCode() {
    // Arrange
    let arguments = ["status", "--yaml"]

    // Act
    let result = CLI.parse(arguments)

    // Assert
    guard case .failure(let error) = result else {
      Issue.record("expected a usage error")
      return
    }
    #expect(
      error.terminalLines() == [
        "multi-scale: unknown option --yaml (MS2000)",
        "  fix: run `multi-scale --help`",
        "  docs: https://github.com/laststance/multi-scale/blob/main/docs/errors.md#ms2000",
      ])
  }

  @Test("A percentage that is not a step is refused before any agent is asked, with the steps in the fix")
  func aWrongPercentageIsRefusedByTheParser() {
    // Arrange
    let text = "999"

    // Act
    let result = ControlParsing.action(text)

    // Assert
    guard case .failure(let failure) = result else {
      Issue.record("expected a failure")
      return
    }
    #expect(failure.code == .notAZoomStep)
    #expect(failure.exitCode == 2)
    #expect(failure.fix == "use one of 100, 110, 125, 150, 175, or `in`, `out` or `reset`")
  }

  @Test("--json without a command is refused instead of starting the menu bar agent")
  func aFlagWithoutItsCommandIsRefused() {
    // Arrange
    let arguments = ["--json"]

    // Act
    let result = CLI.parse(arguments)

    // Assert
    guard case .failure(let error) = result else {
      Issue.record("expected a usage error")
      return
    }
    #expect(
      error.terminalLines() == [
        "multi-scale: --json does not go with starting the agent (MS2000)",
        "  fix: use --json with: doctor, quit, restore, status, zoom",
        "  docs: https://github.com/laststance/multi-scale/blob/main/docs/errors.md#ms2000",
      ])
  }

  @Test("A flag given to a command it does not belong to is refused")
  func aMisplacedFlagIsRefused() {
    // Arrange
    let arguments = ["status", "--foreground"]

    // Act
    let result = CLI.parse(arguments)

    // Assert
    guard case .failure(let error) = result else {
      Issue.record("expected a usage error")
      return
    }
    #expect(error.terminalLines().first == "multi-scale: --foreground does not go with `status` (MS2000)")
  }

  @Test("A percentage with a minus sign is a word, so it is judged as a zoom step and not as an option")
  func aNumberWithASignIsAWord() {
    // Arrange
    let arguments = ["zoom", "Finder", "-50"]

    // Act
    let command = try? CLI.parse(arguments).get()

    // Assert
    #expect(command == .zoom(app: "Finder", action: "-50", json: false))
  }

  @Test("Only the home folder and paths inside it are shortened; a folder that merely begins like it is left alone")
  func theHomeFolderIsShortenedAtPathBoundariesOnly() {
    // Arrange
    let text = "log: /Users/bob/Library/Logs/agent.log, not /Users/bobby/notes.txt, not /private/Users/bob/x, and /Users/bob itself"

    // Act
    let shortened = Redaction.shorten(text, home: "/Users/bob")

    // Assert
    #expect(shortened == "log: ~/Library/Logs/agent.log, not /Users/bobby/notes.txt, not /private/Users/bob/x, and ~ itself")
  }

  @Test("An unknown command and an unknown option are usage errors")
  func unknownWordsAreRefused() {
    // Arrange
    let unknownCommand = ["enlarge"]
    let unknownOption = ["status", "--yaml"]

    // Act
    let first = CLI.parse(unknownCommand)
    let second = CLI.parse(unknownOption)

    // Assert
    #expect((try? first.get()) == nil)
    #expect((try? second.get()) == nil)
  }

  @Test("The help lists every command of the command table")
  func helpComesFromTheCommandTable() {
    // Arrange
    let names = CLI.commands.map(\.name)

    // Act
    let help = CLI.help()

    // Assert
    #expect(names == ["status", "zoom", "restore", "doctor", "quit"])
    for name in names {
      #expect(help.contains("multi-scale \(name)"))
    }
    #expect(CLI.help(for: "zoom")?.contains("100, 110, 125, 150, 175") == true)
  }

  @Test("The help shows every command's usage in full, however long it is")
  func helpNeverCutsAUsageShort() {
    // Arrange
    let expected = "  multi-scale zoom <app> <in|out|reset|PERCENT> [--json]  change one app's zoom"

    // Act
    let help = CLI.help()

    // Assert
    #expect(help.contains(expected))
  }

  @Test("A window title of hundreds of characters is cut short in the notice, so the notice stays on the screen")
  func aLongTitleDoesNotStretchTheNotice() {
    // Arrange: a browser window that is called after its page.
    let title = String(repeating: "A very long page title ", count: 40)

    // Act
    let text = Strings.Notices.partialRestore(restored: 1, total: 2, app: "Safari", title: title)
    let short = Strings.Notices.partialRestore(restored: 1, total: 2, app: "Safari", title: "Inbox")

    // Assert: 59 characters of the title and an ellipsis.
    #expect(text == "1 of 2 windows restored. Safari: 'A very long page title A very long page title A very long p…' was not found.")
    #expect(short == "1 of 2 windows restored. Safari: 'Inbox' was not found.")
  }

  @Test("The help for `quit` names --json, which the command accepts")
  func quitHelpNamesItsOutputFormat() {
    // Arrange
    let command = "quit"

    // Act
    let help = CLI.help(for: command)

    // Assert
    #expect(help?.contains("multi-scale quit [--json]") == true)
  }

  @Test("The text of a zoom request becomes a target and an action")
  func zoomTextIsParsed() {
    // Arrange
    let targets = ["frontmost", "sh.brew.app", "System Settings", "pid:4711"]
    let actions = ["in", "out", "reset", "125", "150%"]

    // Act
    let parsedTargets = targets.map(ControlParsing.target)
    let parsedActions = actions.map { try? ControlParsing.action($0).get() }

    // Assert
    #expect(parsedTargets == [.frontmost, .bundleID("sh.brew.app"), .name("System Settings"), .pid(4711)])
    #expect(parsedActions == [.zoomIn, .zoomOut, .reset, .percent(125), .percent(150)])
  }

  @Test("A fitted zoom is printed with the percentage in effect and the step that was asked for")
  func aFittedZoomIsPrintedHonestly() {
    // Arrange
    let reply = ControlReply(zoom: ZoomOutcome(app: homebrew, requestedStep: 150, appliedPercent: 148, previousPercent: 125, isFittedMaximum: true))

    // Act
    let text = CLIRenderer.text(reply)

    // Assert
    #expect(text.out == ["Homebrew (sh.brew.app): 148%, the largest zoom its windows allow (asked for 150%)"])
    #expect(text.err.isEmpty)
  }

  @Test("Without the agent, status also names the windows a restore could not put back yet")
  func offlineStatusNamesBothCounts() {
    // Arrange: three windows are away, and two of them are waiting since an earlier restore.
    let status = StatusReport(agentRunning: false, version: "0.1.0", windowsAwayFromHome: 3, windowsWaitingForRestore: 2)

    // Act
    let text = CLIRenderer.text(ControlReply(status: status))

    // Assert
    #expect(
      text.out == [
        "multi-scale 0.1.0: the agent is not running",
        "windows away from their real frames: 3",
        "windows that a restore could not put back yet: 2",
        "  fix: run `multi-scale restore` to put them back",
      ])
  }

  @Test("status prints the agent, the permissions, each zoomed app and each level with its memory")
  func statusIsPrinted() {
    // Arrange
    let status = StatusReport(
      agentRunning: true, version: "0.1.0", pid: 4242, accessibility: true, screenRecording: true, tapEnabled: true,
      keeperRunning: true, apps: [AppStatus(name: "Homebrew", bundleID: "sh.brew.app", requestedStep: 150, appliedPercent: 148)],
      levels: [LevelStatus(display: 1, percent: 148, windows: 1, pictureMemoryMB: 41)], windowsAwayFromHome: 1,
      windowsWaitingForRestore: 0)

    // Act
    let text = CLIRenderer.text(ControlReply(status: status))

    // Assert
    #expect(
      text.out == [
        "multi-scale 0.1.0: the agent is running (pid 4242)",
        "permissions: Accessibility granted, Screen Recording granted",
        "event tap: on; keeper: running",
        "zoomed apps:",
        "  Homebrew (sh.brew.app): 148%, asked for 150%",
        "levels:",
        "  display 1 at 148%: 1 window, about 41 MB for its picture",
        "windows away from their real frames: 1; waiting to be restored: 0",
      ])
  }

  @Test("The picture of a 125% level of the test display can hold about 59 MB")
  func pictureMemoryIsDerivedFromTheDisplaySize() {
    // Arrange
    let width = 1382.0
    let height = 897.0

    // Act
    let megabytes = LevelStatus.pictureMemoryMB(width: width, height: height)

    // Assert
    #expect(megabytes == 60)
  }

  @Test("A level whose size is not a number, as a damaged record can hold one, is reported with no memory and does not end the agent")
  func aSizeThatIsNoNumberHasNoMemory() {
    // Arrange
    let endlessWidth = Double.infinity
    let noHeight = Double.nan

    // Act
    let endless = LevelStatus.pictureMemoryMB(width: endlessWidth, height: 897)
    let none = LevelStatus.pictureMemoryMB(width: 1382, height: noHeight)

    // Assert
    #expect(endless == 0)
    #expect(none == 0)
  }

  @Test("JSON output carries the same failure as the text and shows the home folder as a tilde")
  func jsonIsRedacted() {
    // Arrange
    let failure = MSFailure(.unexpected, what: "unexpected failure: boom", logPath: "/Users/someone/Library/Logs/multi-scale/agent.log")

    // Act
    let json = CLIRenderer.json(.failed(failure), home: "/Users/someone")
    let text = CLIRenderer.text(.failed(failure), home: "/Users/someone")

    // Assert
    #expect(json.contains("\"logPath\" : \"~/Library/Logs/multi-scale/agent.log\""))
    #expect(json.contains("\"exitCode\" : 1"))
    #expect(!json.contains("/Users/someone"))
    #expect(text.err.last == "  log: ~/Library/Logs/multi-scale/agent.log")
  }

  @Test("A path typed on the command line is shown with a tilde in the complaint about it")
  func aUsageErrorDoesNotShowTheHomeFolder() {
    // Arrange: `multi-scale status /Users/someone/project`.
    let error = UsageError("status takes no argument, got \"/Users/someone/project\"", fix: "run `multi-scale status --help`")

    // Act
    let lines = error.terminalLines(home: "/Users/someone")

    // Assert
    #expect(lines.first == "multi-scale: status takes no argument, got \"~/project\" (MS2000)")
  }

  @Test("A quit that brought every window on record back and left another on a display says both")
  func aFailedQuitStillSaysWhatCameBack() {
    // Arrange: two windows restored; a window of another app is still on one of the tool's displays.
    var reply = ControlReply.failed(
      MSFailure(.partialRestore, what: "a window is still on one of multi-scale's displays, and could not be moved"))
    reply.restore = RestoreReport(restored: 2, missing: [])
    // And the ordinary partial restore, whose failure names the count itself.
    let missing = RestoreReport(restored: 1, missing: [RestoreReport.Missing(appName: "Notes", bundleID: "com.example.notes", title: "")])
    var partial = ControlReply.failed(MSFailure(.partialRestore, what: Strings.Failures.partialRestore(missing)))
    partial.restore = missing

    // Act
    let text = CLIRenderer.text(reply, home: "/Users/someone")
    let partialText = CLIRenderer.text(partial, home: "/Users/someone")

    // Assert
    #expect(text.out == ["restored 2 of 2 windows"])
    #expect(text.err.first == "multi-scale: a window is still on one of multi-scale's displays, and could not be moved (MS5001)")
    #expect(partialText.out == [])
  }

  @Test("restore-only takes the name of the restore that started it, and no word that is part of a path")
  func restoreOnlyTakesTheAskersName() {
    // Arrange
    let byTheKeeper = ["restore-only", "--after-crash"]
    let byTheKeeperAfterAQuit = ["restore-only", "--after-quit"]
    let byTheCommandLine = ["restore-only", "6B29FC40-CA47-1067-B31D-00DD010662DA"]
    let notNames = ["../../somewhere", "a/b", "a.b", "a b", "", String(repeating: "a", count: 65)]

    // Act
    let parsed = [byTheKeeper, byTheKeeperAfterAQuit, byTheCommandLine].map { try? CLI.parse($0).get() }
    let refused = notNames.map { try? CLI.parse(["restore-only", $0]).get() }

    // Assert
    #expect(
      parsed == [
        .restoreOnly(afterCrash: true, afterQuit: false, askedBy: nil), .restoreOnly(afterCrash: false, afterQuit: true, askedBy: nil),
        .restoreOnly(afterCrash: false, afterQuit: false, askedBy: RestoreAsker("6B29FC40-CA47-1067-B31D-00DD010662DA")!),
      ])
    #expect(refused == [nil, nil, nil, nil, nil, nil])
  }

  @Test("Two invocations of `multi-scale restore` never share a result file, also when the second gets the first one's process number")
  func everyRestoreHasANameOfItsOwn() {
    // Arrange: one process asks twice, which is what a reused process number comes to.
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/state", isDirectory: true))

    // Act
    let askers = [RestoreAsker(), RestoreAsker()]
    let files = Set(askers.map { layout.restoreResultURL(askedBy: $0).lastPathComponent })
    let understood = askers.map { RestoreAsker($0.name) }

    // Assert: the files differ, and the run understands the name that it is given.
    #expect(files.count == 2)
    #expect(understood == askers)
  }
  @Test("A command line that cannot be understood still answers as JSON when it asked for JSON")
  func aUsageErrorCarriesAJSONShape() {
    // Arrange: the mistake the issue names — `zoom` without its action,
    // with `--json` on the line.
    let parsed = CLI.parse(["zoom", "frontmost", "--json"])

    // Act
    guard case .failure(let usage) = parsed else {
      Issue.record("the command line was understood although it should not be")
      return
    }
    let json = CLIRenderer.json(.failed(usage.failure), home: "/Users/tester")

    // Assert: the answer is the failure shape every other JSON answer has —
    // the usage code, what was wrong and the fix — not terminal text.
    #expect(json.contains("\"code\" : \"MS2000\""))
    #expect(json.contains("\"what\""))
    #expect(json.contains("\"fix\""))
    #expect(!json.contains("multi-scale: "))
  }

}

@Suite("Error contract")
struct ErrorContractTests {
  @Test("A failure prints what failed with its code, what was left changed, the context, the fix and the link, in that order")
  func aFailureHasTheContractsShape() {
    // Arrange
    let failure = MSFailure(
      .appWillNotShrink,
      what: "zoom Homebrew (sh.brew.app) to 150% refused: the app will not shrink below 1152x732, and 150% needs 1152x723",
      leftChanged: "nothing; the window is back at 1728x1084",
      fix: "run `multi-scale zoom sh.brew.app 125`, the largest step at which the window fits",
      context: "multi-scale 0.1.0, macOS 27.2.1, display 1728x1117")

    // Act
    let lines = failure.terminalLines()

    // Assert
    #expect(
      lines == [
        "multi-scale: zoom Homebrew (sh.brew.app) to 150% refused: the app will not shrink below 1152x732, and 150% needs 1152x723 (MS2001)",
        "  left changed: nothing; the window is back at 1728x1084",
        "  context: multi-scale 0.1.0, macOS 27.2.1, display 1728x1117",
        "  fix: run `multi-scale zoom sh.brew.app 125`, the largest step at which the window fits",
        "  docs: https://github.com/laststance/multi-scale/blob/main/docs/errors.md#ms2001",
      ])
  }

  @Test("A failure as JSON carries the link to its code's entry, as the terminal does")
  func anEncodedFailureCarriesItsLink() throws {
    // Arrange
    let failure = MSFailure(.agentNotRunning, what: "the multi-scale agent is not running")

    // Act
    let encoded = String(decoding: try JSONEncoder().encode(failure), as: UTF8.self)
    let decoded = try JSONDecoder().decode(MSFailure.self, from: Data(encoded.utf8))

    // Assert
    #expect(encoded.contains("\"docs\":\"https:\\/\\/github.com\\/laststance\\/multi-scale\\/blob\\/main\\/docs\\/errors.md#ms4001\""))
    #expect(decoded == failure)
  }

  @Test("A failure that travels to the command line carries no window title")
  func anEncodedFailureCarriesNoWindowTitle() throws {
    // Arrange
    let failure = MSFailure(
      .captureFailed, what: "zoom Homebrew (sh.brew.app) stopped",
      restore: RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Salary 2026.numbers")]))

    // Act
    let encoded = String(decoding: try JSONEncoder().encode(failure), as: UTF8.self)
    let decoded = try JSONDecoder().decode(MSFailure.self, from: Data(encoded.utf8))

    // Assert
    #expect(encoded.contains("Salary") == false)
    #expect(decoded.restore == nil)
    #expect(decoded.what == "zoom Homebrew (sh.brew.app) stopped")
  }

  @Test("Exit codes: usage is 2, a missing precondition 3, no agent 4, a refusing app 5, anything else 1")
  func exitCodesFollowTheFailureClass() {
    // Arrange
    let codes: [MSCode] = [
      .noSuchApp, .notAZoomStep, .accessibilityNotGranted, .virtualDisplayUnavailable, .agentNotRunning, .appWillNotShrink, .appDidNotAnswer, .sizeStillOwed,
      .partialRestore, .unexpected,
    ]

    // Act
    let exitCodes = codes.map(\.exitCode)

    // Assert
    #expect(exitCodes == [2, 2, 3, 3, 4, 5, 5, 5, 1, 1])
  }

  @Test("Every code has a fix, a statement of what is left changed, and an entry in docs/errors.md")
  func everyCodeIsDocumented() throws {
    // Arrange
    let document = try String(contentsOf: repositoryRoot.appendingPathComponent("docs/errors.md"), encoding: .utf8)
    let headings = document.split(separator: "\n").filter { $0.hasPrefix("## ") }.map { String($0.dropFirst(3)) }

    // Act
    let codes = MSCode.allCases.map(\.rawValue)

    // Assert
    #expect(headings == codes)
    for code in MSCode.allCases {
      #expect(!code.defaultFix.isEmpty)
      #expect(!code.defaultLeftChanged.isEmpty)
      #expect(code.docsURL.hasSuffix("#\(code.rawValue.lowercased())"))
    }
  }

  @Test("The title a notice shows for a code is the lead of its entry in docs/errors.md, and MS1003's fits both of its causes")
  func everyTitleIsTheLeadOfItsEntry() throws {
    // Arrange
    let document = try String(contentsOf: repositoryRoot.appendingPathComponent("docs/errors.md"), encoding: .utf8)
    let entries = document.components(separatedBy: "\n## ").dropFirst()

    // Act: the code and the bold lead of each entry ("MS1001\n\n**Accessibility not granted.** multi-scale moves ...").
    let leads = entries.map { entry in
      let lines = entry.components(separatedBy: "\n")
      return "\(lines[0]): \(lines.first { $0.hasPrefix("**") }?.components(separatedBy: "**")[1] ?? "")"
    }

    // Assert
    #expect(leads == MSCode.allCases.map { "\($0.rawValue): \($0.title)." })
    #expect(MSCode.grantRefusedForThisBuild.title == "Enabled in System Settings but still refused")
  }

  @Test("No file of the pure core imports AppKit, Accessibility or ScreenCaptureKit")
  func theCoreStaysPure() throws {
    // Arrange
    let core = repositoryRoot.appendingPathComponent("Sources/MultiScaleCore")
    let forbidden = ["AppKit", "ApplicationServices", "ScreenCaptureKit", "Cocoa", "SwiftUI", "CPrivateAPI"]
    let files =
      FileManager.default.enumerator(at: core, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []

    // Act
    var offenders: [String] = []
    for file in files {
      let source = try String(contentsOf: file, encoding: .utf8)
      for line in source.split(separator: "\n") where forbiddenImport(in: line, of: forbidden) != nil {
        offenders.append("\(file.lastPathComponent): \(line)")
      }
    }

    // Assert
    #expect(files.count >= 15)
    #expect(offenders == [])
  }

  @Test("The check for imports the core must not have sees one behind an attribute, and one of a single declaration")
  func aForbiddenImportIsSeenInEveryForm() {
    // Arrange
    let lines: [Substring] = [
      "import AppKit", "@preconcurrency import AppKit", "  @_exported import SwiftUI", "import struct AppKit.NSRect", "import Foundation",
      "// import AppKit is what the core must not do", "let importAppKit = 1",
    ]

    // Act
    let found = lines.map { forbiddenImport(in: $0, of: ["AppKit", "SwiftUI"]) }

    // Assert
    #expect(found == ["AppKit", "AppKit", "SwiftUI", "AppKit", nil, nil, nil])
  }
}

/// The forbidden module a line of Swift imports, if it imports one.
///
/// A line can import in several ways: plainly, behind an attribute
/// (`@preconcurrency import AppKit`), or one declaration of a module
/// (`import struct AppKit.NSRect`). Each makes the core depend on the module.
///
/// - Parameters:
///   - line: One line of a source file.
///   - modules: The modules the core must not import.
private func forbiddenImport(in line: Substring, of modules: [String]) -> String? {
  var words = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
  // Attributes stand before the keyword.
  while let first = words.first, first.hasPrefix("@") { words.removeFirst() }
  guard words.first == "import", words.count >= 2 else { return nil }
  // "import struct AppKit.NSRect": the kind of declaration stands before the module.
  let kinds: Set<Substring> = ["class", "struct", "enum", "protocol", "func", "var", "let", "typealias"]
  let named = kinds.contains(words[1]) && words.count >= 3 ? words[2] : words[1]
  let module = named.split(separator: ".").first.map(String.init) ?? ""
  return modules.contains(module) ? module : nil
}

@Suite("Journal file and local sockets")
struct FilesAndSocketsTests {
  @Test("A journal written by a newer version, with fields this build does not know, still gives the recovery fields")
  func aNewerJournalStillDecodes() throws {
    // Arrange
    let newer = """
      {"schema": 9, "writer": "9.9.9", "somethingNew": {"a": 1},
       "entries": [{"pid": 100, "windowNumber": 11, "title": "Main", "realFrame": [[220, 225], [900, 632]],
                    "state": "paused-by-the-future", "futureField": true}]}
      """

    // Act
    let journal = try JSONDecoder().decode(Journal.self, from: Data(newer.utf8))

    // Assert
    #expect(journal.schema == 9)
    #expect(journal.entries.count == 1)
    #expect(journal.entries[0].pid == 100)
    #expect(journal.entries[0].windowNumber == 11)
    #expect(journal.entries[0].title == "Main")
    #expect(journal.entries[0].realFrame == CGRect(x: 220, y: 225, width: 900, height: 632))
    #expect(journal.entries[0].state.rawValue == "paused-by-the-future")
    #expect(journal.entries[0].percent == 100)
  }

  @Test("A damaged journal set aside by an earlier start is named in the evidence the next start reads")
  func aJournalSetAsideIsNamedInTheEvidence() throws {
    // Arrange: a start moved a damaged journal aside and then failed before it could say so.
    // What is left is the quarantined file beside a journal that knows nothing of it.
    let folder = temporaryFolder()
    let url = folder.appendingPathComponent("journal.json")
    let damaged = folder.appendingPathComponent("journal.unreadable-1700000000-deadbeef.json")
    try Data("not a journal".utf8).write(to: damaged)
    let store = FileJournalStore(url: url)

    // Act: the next start reads the journal.
    _ = try store.load()

    // Assert: the damage that was set aside is named, so the user can be told of it.
    #expect(store.unreadableDisplacedEvidenceNames == ["journal.unreadable-1700000000-deadbeef.json"])
  }

  @Test("The journal file can only be read by its owner, holds no window title, and survives a save and a load")
  func theJournalFileIsPrivateAndHoldsNoTitle() throws {
    // Arrange: a window whose title says something about its owner.
    let url = temporaryFolder().appendingPathComponent("journal.json")
    let store = FileJournalStore(url: url)
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Quarterly numbers, not public",
      realFrame: CGRect(x: 220, y: 225, width: 900, height: 632), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632), stateSince: Date(timeIntervalSince1970: 1_800_000_000))

    // Act
    try store.save(Journal(entries: [entry]))
    let onDisk = try String(contentsOf: url, encoding: .utf8)
    let loaded = try store.load()
    let mode = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? Int

    // Assert: a file can be read by every process of the user, also one that may not read window titles.
    #expect(onDisk.contains("Quarterly") == false)
    #expect(onDisk.contains("title") == false)
    #expect(loaded.entries.map(\.title) == [""])
    #expect(loaded.entries.map(\.windowNumber) == [11])
    #expect(loaded.entries.map(\.realFrame) == [CGRect(x: 220, y: 225, width: 900, height: 632)])
    #expect(mode == 0o600)
  }

  @Test("A journal file with a title in it, as builds before the first release wrote, still loads")
  func aJournalWithATitleStillLoads() throws {
    // Arrange
    let earlier = #"{"entries":[{"pid":100,"windowNumber":11,"title":"Main","realFrame":[[220,225],[900,632]]}]}"#

    // Act
    let journal = try JSONDecoder().decode(Journal.self, from: Data(earlier.utf8))

    // Assert
    #expect(journal.entries.map(\.title) == ["Main"])
    #expect(journal.entries.map(\.windowNumber) == [11])
  }

  @Test("A pinned journal moves to the replacement folder when that folder's lock is free")
  func aPinnedJournalMovesIntoAFreeReplacementFolder() throws {
    // Arrange: the agent's lock and journal are in one state folder. The folder is then renamed,
    // and an empty replacement folder is made at the path restore-only mode uses.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let movedAside = root.appendingPathComponent("state-old")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileManager.default.moveItem(at: state, to: movedAside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)

    // Act: the owner writes again. Restore-only mode will look in the replacement, so the record belongs there.
    try store.save(Journal(entries: [entry]))

    // Assert: the public state folder has the record; it is not stranded in the renamed one.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
    #expect(try FileJournalStore(url: movedAside.appendingPathComponent("journal.json")).load().entries.isEmpty)
    #expect(store.folderIsReachable)
    // The migrated owner still excludes restore-only mode and a second agent.
    #expect(try FileLock.take(url: state.appendingPathComponent("agent.lock")) == nil)
  }

  @Test("A pinned journal is not written to a replacement folder another owner locked")
  func aPinnedJournalIsNotWrittenIntoALockedReplacementFolder() throws {
    // Arrange: as above, but another process already owns the replacement folder.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let movedAside = root.appendingPathComponent("state-old")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileManager.default.moveItem(at: state, to: movedAside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let replacementLock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))

    // Act: the replacement's lock must still be alive while the old owner tries to write.
    let result = withExtendedLifetime(replacementLock) {
      Result { try store.save(Journal(entries: [entry])) }
    }

    // Assert: two owners never share one journal. The old owner must not write behind the new owner's back.
    #expect(throws: (any Error).self) { try result.get() }
    #expect(try FileJournalStore(url: journalURL).load().entries.isEmpty)
    #expect(try FileJournalStore(url: movedAside.appendingPathComponent("journal.json")).load().entries.isEmpty)
  }

  @Test("A symlinked pinned journal is not used as recovery evidence")
  func aSymlinkedPinnedJournalIsNotUsedAsRecoveryEvidence() throws {
    // Arrange: a valid journal outside the state folder is exposed through a symlink inside it.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let external = root.appendingPathComponent("external.json")
    try #"{"entries":[{"pid":100,"windowNumber":11,"realFrame":[[220,225],[900,632]]}]}"#.write(to: external, atomically: true, encoding: .utf8)
    let journalURL = state.appendingPathComponent("journal.json")
    try FileManager.default.createSymbolicLink(at: journalURL, withDestinationURL: external)
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)

    // Act
    let result = Result { try store.load() }

    // Assert: a name in the state folder must be the state file itself, not a doorway to another file.
    #expect(throws: (any Error).self) { try result.get() }
  }

  @Test("A group-writable pinned journal is not used as recovery evidence")
  func aGroupWritablePinnedJournalIsNotUsedAsRecoveryEvidence() throws {
    // Arrange: the journal is valid, but another account in the group could change it.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    try #"{"entries":[{"pid":100,"windowNumber":11,"realFrame":[[220,225],[900,632]]}]}"#.write(to: journalURL, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o620], ofItemAtPath: journalURL.path)
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)

    // Act
    let result = Result { try store.load() }

    // Assert
    #expect(throws: (any Error).self) { try result.get() }
  }

  @Test("A pinned journal does not hang when a pipe replaces the state folder")
  func aPinnedJournalDoesNotHangWhenAPipeReplacesTheStateFolder() throws {
    // Arrange: the locked state folder is renamed away, and a pipe with no writer takes its public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let movedAside = root.appendingPathComponent("state-old")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    try FileManager.default.moveItem(at: state, to: movedAside)
    #expect(mkfifo(state.path, 0o600) == 0)

    // Act: asking for the replacement must fail at once. Opening a pipe for reading would otherwise wait for a writer.
    let answered = DispatchSemaphore(value: 0)
    DispatchQueue.global().async {
      _ = pinned.duplicateUsableFileDescriptor()
      answered.signal()
    }

    // Assert
    #expect(answered.wait(timeout: .now() + 5) == .success)
  }

  @Test("A pinned state file that is a pipe does not hang a read")
  func aPinnedStateFileThatIsAPipeDoesNotHangARead() throws {
    // Arrange: the locked state folder holds a pipe with no writer where the journal should be.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let directory = try #require(pinned.duplicateUsableFileDescriptor())
    defer { close(directory) }
    #expect(mkfifo(state.appendingPathComponent("journal.json").path, 0o600) == 0)

    // Act: the read runs in the background because the broken implementation never answers.
    let answered = DispatchSemaphore(value: 0)
    var threw = false
    var returned = false
    DispatchQueue.global().async {
      do {
        _ = try AtomicFile.dataIfPresent(named: "journal.json", inDirectory: directory)
        returned = true
      } catch {
        threw = true
      }
      answered.signal()
    }

    // Assert: a special file is refused at once, not read as the journal.
    #expect(answered.wait(timeout: .now() + 5) == .success)
    #expect(threw)
    #expect(!returned)
  }

  @Test("An unpinned journal that is a pipe does not hang a read")
  func anUnpinnedJournalThatIsAPipeDoesNotHangARead() throws {
    // Arrange: no agent owns the state folder, and a pipe with no writer stands where the journal should be.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let journalPath = state.appendingPathComponent("journal.json").path
    #expect(mkfifo(journalPath, 0o600) == 0)
    let heldOpen = open(journalPath, O_RDWR | O_CLOEXEC)
    try #require(heldOpen >= 0)
    let store = FileJournalStore(url: state.appendingPathComponent("journal.json"))

    // Act: the read runs in the background because a reader with a writer present never reaches EOF.
    let answered = DispatchSemaphore(value: 0)
    var threw = false
    var returned = false
    DispatchQueue.global().async {
      do {
        _ = try store.load()
        returned = true
      } catch {
        threw = true
      }
      answered.signal()
    }

    // Assert: a special file is refused at once, not read as the journal.
    let early = answered.wait(timeout: .now() + 2)
    if early == .timedOut { close(heldOpen) }
    #expect(early == .success)
    #expect(threw)
    #expect(!returned)
  }

  @Test("A state file beyond the size ceiling is not read without end")
  func aStateFileBeyondTheSizeCeilingIsNotReadWithoutEnd() throws {
    // Arrange: a regular file where the journal should be is larger than any state file can legitimately be.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let directory = try #require(pinned.duplicateUsableFileDescriptor())
    defer { close(directory) }
    try Data(repeating: 120, count: 1_048_577).write(to: state.appendingPathComponent("journal.json"))

    // Act / Assert: the read stops at the ceiling instead of trusting endless damage.
    #expect(throws: (any Error).self) {
      _ = try AtomicFile.dataIfPresent(named: "journal.json", inDirectory: directory)
    }
  }

  @Test("A journal beyond the size ceiling is not written over the record that is there")
  func aJournalBeyondTheSizeCeilingIsNotWritten() throws {
    // Arrange: a small journal is already safe on disk, and a later state would be too large to read back.
    let url = temporaryFolder().appendingPathComponent("journal.json")
    func entry(window: WindowID) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let store = FileJournalStore(url: url)
    try store.save(Journal(entries: [entry(window: 11)]))
    let oversized = Journal(entries: (0..<3000).map { entry(window: WindowID($0 + 1000)) })

    // Act
    let result = Result { try store.save(oversized) }

    // Assert: the write is refused before it can authorize window moves; the readable record stays.
    #expect(throws: (any Error).self) { try result.get() }
    if case .failure(let error) = result { #expect((error as? POSIXError)?.code == .EFBIG) }
    #expect(try store.load().entries.map(\.windowNumber) == [11])
  }

  @Test("A valid oversized journal written by an affected version is recovered")
  func aValidOversizedJournalIsRecovered() throws {
    // Arrange: a locked state folder holds a valid journal that is already over the normal input ceiling.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    func entry(window: WindowID) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let entries = (0..<3000).map { entry(window: WindowID($0 + 1000)) }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(Journal(entries: entries))
    #expect(data.count > 1_048_576)
    try data.write(to: state.appendingPathComponent("journal.json"))
    let store = FileJournalStore(url: state.appendingPathComponent("journal.json"), pinnedDirectory: pinned)

    // Act
    let recovered = try store.load()

    // Assert: a journal this version could have written is evidence, not damage.
    #expect(recovered.entries.count == 3000)
    #expect(recovered.entries.first?.windowNumber == 1000)
  }

  @Test("A valid oversized replacement journal is reconciled")
  func aValidOversizedReplacementJournalIsReconciled() throws {
    // Arrange: an unseen pinned folder holds valid recovery evidence beyond the normal input ceiling.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    func entry(window: WindowID) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let entries = (0..<3000).map { entry(window: WindowID($0 + 1000)) }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let data = try encoder.encode(Journal(entries: entries))
    try data.write(to: state.appendingPathComponent("journal.json"))
    let store = FileJournalStore(url: state.appendingPathComponent("journal.json"), pinnedDirectory: pinned)

    // Act
    let reconciled = try store.reconciled(with: Journal())

    // Assert
    #expect(data.count > 1_048_576)
    #expect(reconciled.entries.count == 3000)
  }

  @Test("An unreadable oversized journal can still be moved aside")
  func anUnreadableOversizedJournalCanStillBeMovedAside() throws {
    // Arrange: a pinned journal is damaged and already beyond the normal input ceiling.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    try Data(repeating: 120, count: 1_048_577).write(to: journalURL)
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    #expect(throws: JournalError.unreadable(path: journalURL.path)) { try store.load() }

    // Act
    let movedAside = store.quarantine()

    // Assert: recovery is not blocked forever by evidence the normal reader cannot load.
    let movedURL = try #require(movedAside.map { URL(fileURLWithPath: $0) })
    #expect(FileManager.default.fileExists(atPath: journalURL.path) == false)
    #expect((try Data(contentsOf: movedURL)).count == 1_048_577)
  }

  @Test("A state folder that cannot store crash-recovery attributes is refused before use")
  func aStateFolderThatCannotStoreCrashRecoveryAttributesIsRefusedBeforeUse() throws {
    // Arrange: the lock is taken in a private folder whose attribute writes are refused.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let attributeWriter: (Int32, String, String) -> Int32 = { _, _, _ in
      __error().pointee = ENOTSUP
      return -1
    }
    let expected = StateStorageError.crashRecoveryAttributesUnavailable(
      path: state.path, reason: String(cString: strerror(ENOTSUP)))

    // Act / Assert: startup must refuse the folder before the first journal or settings save.
    #expect(throws: expected) {
      try pinned.validateCrashRecoveryAttributes(attributeWriter: attributeWriter)
    }
    _ = lock
  }

  @Test("The agent refuses a state folder before use when crash-recovery attributes are unavailable")
  func theAgentRefusesAStateFolderBeforeUseWhenCrashRecoveryAttributesAreUnavailable() throws {
    // Arrange: startup reaches the validation point with a folder that cannot be accepted.
    let state = temporaryFolder().appendingPathComponent("state")
    let layout = PathLayout(stateDirectory: state)
    let expected = StateStorageError.crashRecoveryAttributesUnavailable(path: state.path, reason: "Operation not supported")
    let runtime = AgentRuntime(layout: layout) { _ in throw expected }

    // Act / Assert: the agent never reaches the first journal or settings write.
    #expect(throws: expected) { try runtime.start() }
  }

  @Test("A usable state folder proves crash-recovery attributes before use")
  func aUsableStateFolderProvesCrashRecoveryAttributesBeforeUse() throws {
    // Arrange
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))

    // Act
    try pinned.validateCrashRecoveryAttributes()
    let names = try FileManager.default.contentsOfDirectory(atPath: state.path)

    // Assert: acceptance leaves no probe behind.
    #expect(names.contains { $0.hasPrefix(".multi-scale-xattr-probe-") } == false)
    _ = lock
  }

  @Test("An atomic write is not accepted after its folder leaves the public path")
  func anAtomicWriteIsNotAcceptedAfterItsFolderLeavesThePublicPath() throws {
    // Arrange: a write is in progress in the folder that was public when it began.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let directory = try #require(pinned.duplicateUsableFileDescriptor())
    defer { close(directory) }

    // Act: the public path is renamed away while the write is still being accepted.
    try FileManager.default.moveItem(at: state, to: aside)

    // Assert: bytes may reach the renamed folder, but the write must not authorize a window move.
    #expect(throws: (any Error).self) {
      try AtomicFile.write(Data("write-ahead".utf8), named: "journal.json", inDirectory: directory, ownershipIsCurrent: pinned.namesPublicDirectory)
    }
  }

  @Test("An empty write that loses its folder does not erase the replacement's journal")
  func anEmptyWriteThatLosesItsFolderDoesNotEraseTheReplacementJournal() throws {
    // Arrange: the write begins in the original folder; the public path is replaced before acceptance.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    var replaced = false
    var ownershipChecks = 0
    let ownershipValidation = { (_: Int32) -> Bool in
      ownershipChecks += 1
      // The first check is before the commit; this test exercises loss after it.
      guard ownershipChecks > 1 else { return true }
      guard !replaced else { return false }
      replaced = true
      try? FileManager.default.moveItem(at: state, to: aside)
      try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
      let backup = JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
      _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
      return false
    }
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned, ownershipValidation: ownershipValidation)

    // Act
    #expect(throws: (any Error).self) { try store.save(Journal()) }

    // Assert: the replacement's recovery evidence was not unlinked by the failed write's fallback.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("A pinned write that displaces a newer journal refuses its stale write")
  func aPinnedWriteThatDisplacesANewerJournalRefusesItsStaleWrite() throws {
    // Arrange: a backup arrives after the journal was inspected but before the write commits.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    var restored = false
    let ownershipValidation = { (_: Int32) -> Bool in
      guard !restored else { return true }
      restored = true
      _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
      return true
    }
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned, ownershipValidation: ownershipValidation)

    // Act
    #expect(throws: JournalError.changedWhileMeasuring) { try store.save(Journal()) }

    // Assert: the exact evidence displaced by the commit is still the journal.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("An empty write that loses the journal creation race preserves the evidence that won")
  func anEmptyWriteThatLosesTheJournalCreationRacePreservesTheEvidenceThatWon() throws {
    // Arrange: no journal exists when the empty write is measured; a backup wins the create race.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    var restored = false
    let store = FileJournalStore(
      url: journalURL, pinnedDirectory: pinned,
      ownershipValidation: { _ in true },
      beforePinnedExclusiveCreate: {
        guard !restored else { return }
        restored = true
        _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
      })

    // Act: the exclusive create loses to the backup.
    #expect(throws: JournalError.changedWhileMeasuring) { try store.save(Journal()) }

    // Assert: the losing empty write must not unlink the evidence that won.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("An empty write that fails after evidence arrives does not erase that evidence")
  func anEmptyWriteThatFailsAfterEvidenceArrivesDoesNotEraseThatEvidence() throws {
    // Arrange: no journal is measured; a backup arrives before the commit, and the commit then fails.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    var restored = false
    var ownershipChecks = 0
    let store = FileJournalStore(
      url: journalURL, pinnedDirectory: pinned,
      ownershipValidation: { _ in
        ownershipChecks += 1
        // The first check is inside the atomic write. Refusing it makes the
        // staged write fail after the backup has arrived in the same directory.
        if ownershipChecks == 1, !restored {
          restored = true
          _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
          return false
        }
        return true
      })

    // Act
    #expect(throws: (any Error).self) { try store.save(Journal()) }

    // Assert: the write failure is reported, never converted into deletion of the evidence.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("A journal conflict preserves evidence written during its resolution")
  func aJournalConflictPreservesEvidenceWrittenDuringItsResolution() throws {
    // Arrange: a backup arrives before the first swap, and a third writer arrives while it is resolved.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let third = JournalEntry(
      pid: 101, bundleID: "sh.third.app", appName: "Third", windowNumber: 12, title: "", realFrame: CGRect(x: 320, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 320, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    var restored = false
    var thirdWritten = false
    let store = FileJournalStore(
      url: journalURL, pinnedDirectory: pinned,
      ownershipValidation: { _ in
        guard !restored else { return true }
        restored = true
        _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
        return true
      },
      beforePinnedConflictResolution: {
        guard !thirdWritten else { return }
        thirdWritten = true
        _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [third]))
      })

    // Act
    #expect(throws: JournalError.changedWhileMeasuring) { try store.save(Journal()) }

    // Assert: resolving the first conflict must not delete the third writer's evidence.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber).sorted() == [11, 12])
  }

  @Test("A visible displaced journal is recovery evidence after a crash")
  func aVisibleDisplacedJournalIsRecoveryEvidenceAfterACrash() throws {
    // Arrange: conflict resolution was interrupted after the public journal became stale.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal())
    try FileJournalStore(url: state.appendingPathComponent("journal.displaced-crash.json")).save(Journal(entries: [backup]))
    let recovered = FileJournalStore(url: journalURL, pinnedDirectory: pinned)

    // Act: a fresh start reads the public journal in the pinned state folder.
    let loaded = try recovered.load()

    // Assert: the visible displaced evidence is not stranded beside the stale public journal.
    #expect(loaded.entries.map(\.windowNumber) == [11])
  }

  @Test("An unpinned journal read finds visible displaced evidence")
  func anUnpinnedJournalReadFindsVisibleDisplacedEvidence() throws {
    // Arrange: offline status and restore use an unpinned store beside a crash-interrupted journal swap.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let journalURL = state.appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal())
    try FileJournalStore(url: state.appendingPathComponent("journal.displaced-crash.json")).save(Journal(entries: [entry]))

    // Act
    let loaded = try FileJournalStore(url: journalURL).load()

    // Assert: an empty public journal does not erase the only remaining window record.
    #expect(loaded.entries.map(\.windowNumber) == [11])
  }

  @Test("A conflict seen by one launch keeps both copies visible, so the next launch still holds the losing frame out")
  func aConflictSeenByOneLaunchKeepsBothCopiesVisibleSoTheNextLaunchStillHoldsTheLosingFrameOut() throws {
    // Arrange: two displaced copies disagree about window 11, and the store is pinned like the agent's.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let contestedOlder = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let contestedNewer = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 40, y: 50, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 40, y: 17, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_100))
    try FileJournalStore(url: journalURL, pinnedDirectory: pinned).save(Journal())
    try FileJournalStore(url: state.appendingPathComponent("journal.displaced-newer.json")).save(Journal(entries: [contestedNewer]))
    try FileJournalStore(url: state.appendingPathComponent("journal.displaced-older.json")).save(Journal(entries: [contestedOlder]))

    // Act: the first launch reads, adopts the merge, and writes the settled journal.
    let firstStore = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let firstJournal = try firstStore.load()
    #expect(firstJournal.entries.count == 1)
    firstStore.noteLastReadAsAdopted()
    try firstStore.save(firstJournal)

    // Assert: the write retired nothing — both witnesses of the conflict are still visible.
    let namesAfterWrite = try FileManager.default.contentsOfDirectory(atPath: state.path)
    #expect(namesAfterWrite.contains("journal.displaced-newer.json"))
    #expect(namesAfterWrite.contains("journal.displaced-older.json"))

    // Act: a fresh store reads what the first launch left — the second restore's starting point.
    let secondStore = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let secondJournal = try secondStore.load()

    // Assert: the dispute is detected again and reported — the loser never passes silently.
    #expect(secondJournal.entries.count == 1)
    #expect(secondStore.conflictedDisplacedEvidenceNames.count == 1)
  }

  @Test("A copy that loses a conflict over one window still answers for its undisputed windows, and reading never writes")
  func aCopyThatLosesAConflictOverOneWindowStillAnswersForItsUndisputedWindows() throws {
    // Arrange: two displaced copies disagree about window 11's frame, and the
    // losing copy alone holds window 22 — undisputed, owed to recovery.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let journalURL = state.appendingPathComponent("journal.json")
    let contestedOlder = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let contestedNewer = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 40, y: 50, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 40, y: 17, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_100))
    let undisputed = JournalEntry(
      pid: 200, bundleID: "sh.brew.other", appName: "Other", windowNumber: 22, title: "", realFrame: CGRect(x: 500, y: 300, width: 700, height: 500),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 500, y: 267, width: 700, height: 500),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal())
    // The newer copy wins the scan order; the older one loses the dispute but
    // alone carries window 22.
    try FileJournalStore(url: state.appendingPathComponent("journal.displaced-newer.json")).save(Journal(entries: [contestedNewer]))
    try FileJournalStore(url: state.appendingPathComponent("journal.displaced-older.json")).save(Journal(entries: [contestedOlder, undisputed]))

    // Act
    let store = FileJournalStore(url: journalURL)
    let loaded = try store.load()

    // Assert: the undisputed window survives the loser's conflict, exactly one
    // frame is on record for the contested window, and the files never moved.
    #expect(loaded.entries.map(\.windowNumber).sorted() == [11, 22])
    #expect(store.conflictedDisplacedEvidenceNames.count == 1)
    let names = try FileManager.default.contentsOfDirectory(atPath: state.path)
    #expect(names.contains("journal.displaced-older.json"))
    #expect(names.contains("journal.displaced-newer.json"))
    #expect(!names.contains { $0.hasPrefix("journal.displaced-conflicted-") })
  }

  @Test("A conflict exposes displaced evidence before resolving it")
  func aConflictExposesDisplacedEvidenceBeforeResolvingIt() throws {
    // Arrange: a backup arrives after measurement and is captured by the first swap.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    var restored = false
    var displacedWasVisible = false
    let store = FileJournalStore(
      url: journalURL, pinnedDirectory: pinned,
      ownershipValidation: { _ in
        guard !restored else { return true }
        restored = true
        _ = try? FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
        return true
      },
      beforePinnedConflictResolution: {
        displacedWasVisible = ((try? FileManager.default.contentsOfDirectory(atPath: state.path)) ?? []).contains { $0.hasPrefix("journal.displaced-") }
      })

    // Act
    _ = try? store.save(Journal())

    // Assert: even this point in resolution is safe to interrupt: the evidence has a visible name.
    #expect(displacedWasVisible)
  }

  @Test("An unreadable displaced journal keeps recovery incomplete")
  func anUnreadableDisplacedJournalKeepsRecoveryIncomplete() throws {
    // Arrange: a crash left preserved evidence that cannot be decoded.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    try Data("not a journal".utf8).write(to: state.appendingPathComponent("journal.displaced-crash.json"))

    // Act: a damaged side file must not block the records every other file still holds.
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(Journal(entries: [entry])).write(to: journalURL)
    let loaded = try FileJournalStore(url: journalURL, pinnedDirectory: pinned).load()

    // Assert: the valid journal's record is recovered, and the damaged evidence is preserved, never replayed or deleted.
    #expect(loaded.entries.map(\.windowNumber) == [11])
    #expect(FileManager.default.fileExists(atPath: state.appendingPathComponent("journal.displaced-crash.json").path))
    #expect(FileJournalStore(url: journalURL, pinnedDirectory: pinned).unreadableDisplacedEvidenceNames.isEmpty)
    let reading = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try reading.load()
    #expect(reading.unreadableDisplacedEvidenceNames == ["journal.displaced-crash.json"])
  }

  @Test("A surviving agent on a legacy endpoint is unreachable from a folder an access list opens")
  func aSurvivingAgentOnALegacyEndpointIsUnreachableFromAnACLOpenedFolder() throws {
    // Arrange: the folder's mode is closed, but an access list entry hands
    // the right to add and remove entries to everybody.
    let suffix = UUID().uuidString.prefix(8)
    let state = URL(fileURLWithPath: "/tmp/ms-upgrade-acl-\(suffix)")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
      try? FileManager.default.removeItem(at: state)
    }
    let layout = PathLayout(stateDirectory: state)
    let listener = try UnixSocket.listen(at: layout.legacyAgentSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyAgentSocketPath)
    }

    // Act: the lock is held exactly as the surviving agent holds it, then the list is added.
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))
    let granted = Process()
    granted.executableURL = URL(fileURLWithPath: "/bin/chmod")
    granted.arguments = ["+a", "everyone allow write,delete,add_file,add_subdirectory", state.path]
    try granted.run()
    granted.waitUntilExit()
    #expect(granted.terminationStatus == 0)
    defer {
      let revoked = Process()
      revoked.executableURL = URL(fileURLWithPath: "/bin/chmod")
      revoked.arguments = ["-a#", "0", state.path]
      try? revoked.run()
      revoked.waitUntilExit()
    }
    let connection = withExtendedLifetime(lock) { CommandLineClient.connectToAgent(layout: layout) }

    // Assert: the mode alone would pass; with the access list the endpoint fails closed.
    #expect(connection == nil)
    if let connection { close(connection) }
  }

  @Test("A journal written by a newer build is unreadable to this one, never stripped")
  func aJournalWrittenByANewerBuildIsUnreadableToThisOneNeverStripped() throws {
    // Arrange: the primary journal decodes, but its schema is one ahead.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    var newer = Journal(entries: [entry])
    newer.schema = Journal.currentSchema + 1
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(newer).write(to: journalURL)

    // Act
    let reading = FileJournalStore(url: journalURL, pinnedDirectory: pinned)

    // Assert: the read fails closed rather than adopting bytes a save would strip.
    #expect(throws: JournalError.self) { try reading.load() }
    #expect(FileManager.default.fileExists(atPath: journalURL.path))
  }

  @Test("A FIFO at the lock path is not held and does not hold the probe")
  func aFIFOAtTheLockPathIsNotHeldAndDoesNotHoldTheProbe() throws {
    // Arrange: a named pipe where the lock file would be.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lockURL = state.appendingPathComponent("agent.lock")
    #expect(mkfifo(lockURL.path, 0o600) == 0)

    // Act / Assert: the probe answers at once instead of waiting for a writer that never comes.
    #expect(FileLock.isHeld(url: lockURL) == nil)
  }

  @Test("A surviving agent on a legacy endpoint is unreachable from a folder other accounts can write")
  func aSurvivingAgentOnALegacyEndpointIsUnreachableFromAWritableFolder() throws {
    // Arrange: the same surviving endpoint, but the state folder is open to other accounts.
    let suffix = UUID().uuidString.prefix(8)
    let state = URL(fileURLWithPath: "/tmp/ms-upgrade-writable-\(suffix)")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    defer {
      try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: state.path)
      try? FileManager.default.removeItem(at: state)
    }
    let layout = PathLayout(stateDirectory: state)
    let listener = try UnixSocket.listen(at: layout.legacyAgentSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyAgentSocketPath)
    }
    // Act: the lock is held exactly as the surviving agent holds it. The
    // folder turns writable only afterwards, the way a restore or an
    // incautious `chmod` degrades it under a live agent.
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: state.path)
    let connection = withExtendedLifetime(lock) { CommandLineClient.connectToAgent(layout: layout) }

    // Assert: a writable folder can swap the socket between check and connect, so the endpoint fails closed.
    #expect(connection == nil)
    if let connection { close(connection) }
  }

  @Test("A displaced copy that cannot be read does not block the records that remain")
  func aDisplacedCopyThatCannotBeReadDoesNotBlockTheRecordsThatRemain() throws {
    // Arrange: valid evidence beside a copy this process cannot open.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(Journal(entries: [entry])).write(to: state.appendingPathComponent("journal.displaced-good.json"))
    let denied = state.appendingPathComponent("journal.displaced-denied.json")
    try encoder.encode(Journal()).write(to: denied)
    try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: denied.path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: denied.path) }

    // Act
    let reading = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let loaded = try reading.load()

    // Assert: the readable record is recovered, the unreadable copy is named and preserved.
    #expect(loaded.entries.map(\.windowNumber) == [11])
    #expect(reading.unreadableDisplacedEvidenceNames == ["journal.displaced-denied.json"])
    #expect(FileManager.default.fileExists(atPath: denied.path))
  }

  @Test("Staging files of interrupted writes are reclaimed, evidence is kept")
  func stagingFilesOfInterruptedWritesAreReclaimedEvidenceIsKept() throws {
    // Arrange: a process died mid-write beside crash recovery evidence. The
    // mark of an interrupted write is on the inode itself; a lookalike name
    // without it is somebody else's file and survives the sweep.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    func staged(_ name: String, markedAs marked: String?) throws {
      let url = state.appendingPathComponent(name)
      try Data("partial".utf8).write(to: url)
      if let marked {
        let descriptor = open(url.path, O_RDONLY)
        #expect(descriptor >= 0)
        #expect(marked.withCString { fsetxattr(descriptor, "com.multiscale.inflight", $0, strlen($0), 0, 0) } == 0)
        close(descriptor)
      }
    }
    try staged(".journal.json.ABC.tmp", markedAs: ".journal.json.ABC.tmp")
    try staged(".journal.displaced-x.json.staged", markedAs: "journal.displaced-x.json")
    try staged("journal.displaced-visible.json", markedAs: "journal.displaced-visible.json")
    try staged(".draft.tmp", markedAs: nil)
    try Data("evidence".utf8).write(to: state.appendingPathComponent("journal.displaced-crash.json"))
    let directory = open(state.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    #expect(directory >= 0)
    defer { close(directory) }

    // Act
    AtomicFile.reclaimInterruptedWrites(inDirectory: directory)

    // Assert: every marked interruption is gone, the visible one included;
    // the unmarked lookalike and the evidence file are untouched.
    #expect(!FileManager.default.fileExists(atPath: state.appendingPathComponent(".journal.json.ABC.tmp").path))
    #expect(!FileManager.default.fileExists(atPath: state.appendingPathComponent(".journal.displaced-x.json.staged").path))
    #expect(!FileManager.default.fileExists(atPath: state.appendingPathComponent("journal.displaced-visible.json").path))
    #expect(FileManager.default.fileExists(atPath: state.appendingPathComponent(".draft.tmp").path))
    #expect(FileManager.default.fileExists(atPath: state.appendingPathComponent("journal.displaced-crash.json").path))
  }

  @Test("A capture orphaned by a crash mid-sweep is reclaimed, never adopted as evidence")
  func aCaptureOrphanedByACrashMidSweepIsReclaimedNeverAdoptedAsEvidence() throws {
    // Arrange: the sweep stamped the debris, renamed it onto its capture name,
    // and died before the unlink. The inode still carries its birth mark — the
    // interrupted write's own staging name — plus the sweep's reclaim stamp.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let capture = "journal.displaced-reclaim-orphan.json"
    let url = state.appendingPathComponent(capture)
    try Data("partial".utf8).write(to: url)
    let descriptor = open(url.path, O_RDWR)
    #expect(descriptor >= 0)
    #expect("journal.displaced-visible.json".withCString { fsetxattr(descriptor, "com.multiscale.inflight", $0, strlen($0), 0, 0) } == 0)
    #expect(capture.withCString { fsetxattr(descriptor, "com.multiscale.reclaim", $0, strlen($0), 0, 0) } == 0)
    close(descriptor)
    let directory = open(state.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    #expect(directory >= 0)
    defer { close(directory) }

    // Act
    AtomicFile.reclaimInterruptedWrites(inDirectory: directory)

    // Assert: the orphaned capture is reclaimed although its birth mark never
    // matched its capture name — the sweep's own stamp is the proof.
    #expect(!FileManager.default.fileExists(atPath: url.path))
  }

  @Test("A capture orphaned by a crash mid-sweep is never scanned as recovery evidence")
  func aCaptureOrphanedByACrashMidSweepIsNeverScannedAsRecoveryEvidence() throws {
    // Arrange: the same orphan, but this time the scan sees it before any
    // sweep — a valid journal the interrupted write never committed must not
    // become recovery evidence through the capture name.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let capture = "journal.displaced-reclaim-orphan.json"
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let url = state.appendingPathComponent(capture)
    try encoder.encode(Journal(entries: [entry])).write(to: url)
    let descriptor = open(url.path, O_RDWR)
    #expect(descriptor >= 0)
    #expect(capture.withCString { fsetxattr(descriptor, "com.multiscale.reclaim", $0, strlen($0), 0, 0) } == 0)
    close(descriptor)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))

    // Act
    let journal = try FileJournalStore(url: state.appendingPathComponent("journal.json"), pinnedDirectory: pinned).load()

    // Assert: the stamped orphan is debris, not evidence — nothing recovered.
    #expect(journal.entries.isEmpty)
  }

  @Test("Two displaced journals disagreeing on a window frame are surfaced as a conflict")
  func twoDisplacedJournalsDisagreeingOnAWindowFrameAreSurfacedAsAConflict() throws {
    // Arrange: two valid backup copies hold the same window at different
    // original frames — the merge cannot prove which is right.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    func entry(frame: CGRect) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: frame,
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: frame,
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    try encoder.encode(Journal(entries: [entry(frame: CGRect(x: 100, y: 100, width: 800, height: 600))]))
      .write(to: state.appendingPathComponent("journal.displaced-older.json"))
    try encoder.encode(Journal(entries: [entry(frame: CGRect(x: 400, y: 300, width: 800, height: 600))]))
      .write(to: state.appendingPathComponent("journal.displaced-newer.json"))

    // Act
    let store = FileJournalStore(url: state.appendingPathComponent("journal.json"), pinnedDirectory: pinned)
    let journal = try store.load()

    // Assert: one frame is recovered, and neither copy passes silently — the
    // contested copy is named for the partial-restore report. The files keep
    // their names: reading never writes, and a read-only status stays one.
    #expect(journal.entries.count == 1)
    #expect(
      store.conflictedDisplacedEvidenceNames == ["journal.displaced-newer.json"] || store.conflictedDisplacedEvidenceNames == ["journal.displaced-older.json"])
  }

  @Test("Two displaced journals agreeing on a window frame surface no conflict")
  func twoDisplacedJournalsAgreeingOnAWindowFrameSurfaceNoConflict() throws {
    // Arrange: identical records in both copies — nothing is contested.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let frame = CGRect(x: 100, y: 100, width: 800, height: 600)
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: frame,
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: frame,
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let data = try encoder.encode(Journal(entries: [entry]))
    try data.write(to: state.appendingPathComponent("journal.displaced-one.json"))
    try data.write(to: state.appendingPathComponent("journal.displaced-two.json"))

    // Act
    let store = FileJournalStore(url: state.appendingPathComponent("journal.json"), pinnedDirectory: pinned)
    let journal = try store.load()

    // Assert
    #expect(journal.entries.count == 1)
    #expect(store.conflictedDisplacedEvidenceNames.isEmpty)
  }

  @Test("A displaced journal the committed write names as its predecessor is not replayed after a crash")
  func aDisplacedJournalNamedAsThePredecessorIsNotReplayedAfterACrash() throws {
    // Arrange: the committed empty journal superseded the occupied one, but the process died before cleanup.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let oldData = try encoder.encode(Journal(entries: [entry]))
    let newData = try encoder.encode(Journal())
    try oldData.write(to: state.appendingPathComponent("journal.displaced-crash.json"))
    try newData.write(to: journalURL)
    let digest = SHA256.hash(data: oldData).map { String(format: "%02x", $0) }.joined()
    let descriptor = open(journalURL.path, O_RDONLY)
    #expect(descriptor >= 0)
    #expect(digest.withCString { fsetxattr(descriptor, "com.multiscale.replaces", $0, strlen($0), 0, 0) } == 0)
    close(descriptor)

    // Act
    let loaded = try FileJournalStore(url: journalURL, pinnedDirectory: pinned).load()

    // Assert: the crash left cleanup behind, not evidence to apply again.
    #expect(loaded.entries.isEmpty)
  }

  @Test("Evidence cleanup never deletes a replacement that arrives after the scan")
  func evidenceCleanupNeverDeletesAReplacementThatArrivesAfterTheScan() throws {
    // Arrange: an adopted displaced journal is redundant; a backup replaces its name before cleanup unlinks it.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let displacedURL = state.appendingPathComponent("journal.displaced-crash.json")
    func entry(_ pid: Int32, _ window: UInt32) -> JournalEntry {
      JournalEntry(
        pid: pid, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    try FileJournalStore(url: displacedURL).save(Journal(entries: [entry(100, 11)]))
    var replaced = false
    let store = FileJournalStore(
      url: journalURL, pinnedDirectory: pinned, ownershipValidation: { _ in true },
      beforeRetiringDisplacedEvidence: {
        guard !replaced else { return }
        replaced = true
        _ = try? FileJournalStore(url: displacedURL).save(Journal(entries: [entry(101, 12)]))
      })
    #expect(try store.load().entries.map(\.windowNumber) == [11])
    store.noteLastReadAsAdopted()

    // Act
    try store.save(Journal())

    // Assert: the replacement is captured and left visible as evidence rather than deleted by the stale scan.
    #expect(try FileJournalStore(url: journalURL, pinnedDirectory: pinned).load().entries.map(\.windowNumber) == [12])
  }

  @Test("A staged journal write is not mistaken for displaced evidence")
  func aStagedJournalWriteIsNotMistakenForDisplacedEvidence() throws {
    // Arrange: a crash before the swap left a fully staged but uncommitted write.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let stagedName = "journal.displaced-staged.json"
    let stagedURL = state.appendingPathComponent(stagedName)
    try FileJournalStore(url: stagedURL).save(Journal(entries: [entry]))
    let descriptor = open(stagedURL.path, O_RDONLY)
    #expect(descriptor >= 0)
    let marked = stagedName.withCString { fsetxattr(descriptor, "com.multiscale.inflight", $0, strlen($0), 0, 0) }
    close(descriptor)
    #expect(marked == 0)

    // Act
    let loaded = try FileJournalStore(url: journalURL, pinnedDirectory: pinned).load()

    // Assert: a write that never committed is not recovery evidence.
    #expect(loaded.entries.isEmpty)
  }

  @Test("A displaced journal consumed by a restore is retired after the next write")
  func aDisplacedJournalConsumedByARestoreIsRetiredAfterTheNextWrite() throws {
    // Arrange: startup adopts the displaced evidence, then every window is back.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let displacedURL = state.appendingPathComponent("journal.displaced-crash.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: displacedURL).save(Journal(entries: [entry]))
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    #expect(try store.load().entries.map(\.windowNumber) == [11])
    store.noteLastReadAsAdopted()

    // Act: the successful empty write makes the adopted evidence redundant.
    try store.save(Journal())

    // Assert: a later launch cannot replay the already-consumed restore.
    #expect(FileManager.default.fileExists(atPath: displacedURL.path) == false)
  }

  @Test("A pinned journal returns to its original folder without locking itself out")
  func aPinnedJournalReturnsToItsOriginalFolderWithoutLockingItselfOut() throws {
    // Arrange: the owner adopts a replacement folder, and the original folder then comes back to the public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let originalAside = root.appendingPathComponent("state-original")
    let replacementAside = root.appendingPathComponent("state-replacement")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileManager.default.moveItem(at: state, to: originalAside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try store.save(Journal(entries: [entry]))

    // Act: the replacement goes aside and the original directory returns.
    try FileManager.default.moveItem(at: state, to: replacementAside)
    try FileManager.default.moveItem(at: originalAside, to: state)
    try store.save(Journal(entries: [entry]))

    // Assert: the journal is written where restore-only mode will look.
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("A replacement folder's journal is reconciled before a pinned write")
  func aReplacementJournalIsReconciledBeforeAPinnedWrite() throws {
    // Arrange: the owner starts in one folder, and a restored backup takes the public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))

    // Act: the first pinned write adopts the replacement folder.
    let written = try store.save(Journal())

    // Assert: the backup's recovery entry is reconciled into what is written.
    #expect(written.entries.map(\.windowNumber) == [11])
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("A journal restored into an already adopted folder is reconciled by its contents")
  func aJournalRestoredIntoAnAlreadyAdoptedFolderIsReconciledByItsContents() throws {
    // Arrange: the directory stays the same; only the recovery file is replaced.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))

    // Act
    let reconciled = try store.reconciled(with: Journal())

    // Assert: adoption belongs to the file contents, not merely to the directory inode.
    #expect(reconciled.entries.map(\.windowNumber) == [11])
  }

  @Test("A journal that appears after an empty replacement is first seen is still reconciled")
  func aJournalThatAppearsAfterAnEmptyReplacementIsFirstSeenIsStillReconciled() throws {
    // Arrange: the first read-only reconciliation sees the replacement before its backup file arrives.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    #expect(try store.reconciled(with: Journal()).entries.isEmpty)
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))

    // Act: the write-ahead happens after the backup file arrived.
    let written = try store.save(Journal())

    // Assert: the late-arriving evidence is not overwritten unseen.
    #expect(written.entries.map(\.windowNumber) == [11])
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("An unpinned write that refuses changed evidence leaves the newer journal in place")
  func anUnpinnedWriteThatRefusesChangedEvidenceLeavesTheNewerJournal() throws {
    // Arrange: the measurement starts before a restored backup arrives.
    let journalURL = temporaryFolder().appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL)
    let version = try store.measurementVersion()
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    _ = try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
    let backupBytes = try Data(contentsOf: journalURL)

    // Act: an empty write measured before the backup arrived is refused.
    #expect(throws: JournalError.changedWhileMeasuring) { try store.save(Journal(), matching: version) }

    // Assert: the refusal must not delete the evidence it detected.
    #expect(try Data(contentsOf: journalURL) == backupBytes)
  }

  @Test("A pinned write refuses journal evidence that changed during measurement")
  func aPinnedWriteRefusesEvidenceThatChangedDuringMeasurement() throws {
    // Arrange: a measurement starts while the replacement folder has no journal.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    #expect(try store.reconciled(with: Journal()).entries.isEmpty)
    let version = try store.measurementVersion()
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let backupJournal = Journal(entries: [backup])
    _ = try FileJournalStore(url: journalURL).save(backupJournal)
    let backupBytes = try Data(contentsOf: journalURL)

    // Act: the write-ahead measured before the backup arrived.
    #expect(throws: JournalError.changedWhileMeasuring) { try store.save(Journal(), matching: version) }

    // Assert: the evidence was not overwritten by the stale measurement.
    #expect(try Data(contentsOf: journalURL) == backupBytes)
  }

  @Test("Evidence reconciled after measurement still invalidates that measurement")
  func evidenceReconciledAfterMeasurementInvalidatesIt() throws {
    // Arrange: the measurement starts before the backup is even seen.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let version = try store.measurementVersion()
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    _ = try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))

    // Act: reconciliation imports the backup, but only after the measurement's version was fixed.
    let reconciled = try store.reconciled(with: Journal())

    // Assert: the first measurement must start over; a fresh one may use the imported evidence.
    #expect(reconciled.entries.map(\.windowNumber) == [11])
    #expect(throws: JournalError.changedWhileMeasuring) { try store.save(reconciled, matching: version) }
    let fresh = try store.measurementVersion()
    #expect(try store.save(reconciled, matching: fresh).entries.map(\.windowNumber) == [11])
  }

  @Test("A store's own write does not invalidate a measurement version")
  func aStoresOwnWriteDoesNotInvalidateAMeasurementVersion() throws {
    // Arrange: correction or restore work may write between measurement and write-ahead.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    let version = try store.measurementVersion()

    // Act
    _ = try store.save(Journal())
    let written = try store.save(Journal(), matching: version)

    // Assert
    #expect(written.entries.isEmpty)
  }

  @Test("A pinned write accepts evidence that is unchanged since measurement")
  func aPinnedWriteAcceptsEvidenceUnchangedSinceMeasurement() throws {
    // Arrange: the same replacement directory and journal remain untouched.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    _ = try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
    let version = try store.measurementVersion()

    // Act
    let written = try store.save(Journal(), matching: version)

    // Assert: reconciliation still happens when the evidence never changed.
    #expect(written.entries.map(\.windowNumber) == [11])
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("A running journal wins conflicts while a replacement keeps its other windows")
  func aRunningJournalWinsConflictsWhileAReplacementKeepsItsOtherWindows() throws {
    // Arrange: a restored backup has an older record of one window and evidence of another.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let older = JournalEntry(
      pid: 100, bundleID: "", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let other = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 12, title: "", realFrame: CGRect(x: 20, y: 25, width: 700, height: 500),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 20, y: 2, width: 700, height: 500),
      stateSince: Date(timeIntervalSince1970: 1_800_000_001))
    try FileJournalStore(url: journalURL).save(Journal(entries: [older, other]))
    let current = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 1100, height: 700),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 1100, height: 700),
      stateSince: Date(timeIntervalSince1970: 1_800_000_100))

    // Act
    let written = try store.save(Journal(entries: [current]))

    // Assert: no duplicate is made for the legacy record, and the unrelated backup window survives.
    #expect(written.entries.count == 2)
    #expect(written.entries.first { $0.windowNumber == 11 }?.realFrame.width == 1100)
    #expect(written.entries.contains { $0.windowNumber == 12 && $0.realFrame.width == 700 })
  }

  @Test("A returning original folder does not resurrect its stale journal")
  func aReturningOriginalFolderDoesNotResurrectItsStaleJournal() throws {
    // Arrange: the original folder's journal was read at start, but resolution was written only to the replacement.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let originalAside = root.appendingPathComponent("state-original")
    let replacementAside = root.appendingPathComponent("state-replacement")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let stale = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal(entries: [stale]))
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: originalAside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try store.save(Journal())

    // Act: the original folder, whose file was never updated meanwhile, returns.
    try FileManager.default.moveItem(at: state, to: replacementAside)
    try FileManager.default.moveItem(at: originalAside, to: state)
    try store.save(Journal())

    // Assert: the stale pre-resolution entry is not resurrected.
    #expect(try FileJournalStore(url: journalURL).load().entries.isEmpty)
  }

  @Test("An unreadable replacement journal is never erased by an empty write")
  func anUnreadableReplacementJournalIsNeverErasedByAnEmptyWrite() throws {
    // Arrange: a restored backup whose journal is damaged takes the public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try Data("not a journal".utf8).write(to: journalURL)

    // Act: the running agent tries to write its empty journal, then compares the file as the engine does.
    #expect(throws: (any Error).self) { try store.save(Journal()) }
    _ = try? store.load()

    // Assert: the failed comparison did not make the damaged replacement safe to overwrite.
    #expect(throws: (any Error).self) { try store.save(Journal()) }
    #expect(try Data(contentsOf: journalURL) == Data("not a journal".utf8))
  }

  @Test("A comparison read does not make a newer replacement journal safe to overwrite")
  func aComparisonReadDoesNotMakeANewerReplacementJournalSafeToOverwrite() throws {
    // Arrange: a write already refused the replacement because a future version wrote its journal.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try store.load()
    store.noteLastReadAsAdopted()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let newer = #"{"schema":2,"writer":"future","entries":[],"levels":[]}"#
    try Data(newer.utf8).write(to: journalURL)
    #expect(throws: (any Error).self) { try store.save(Journal()) }

    // Act: a failed write is followed by the engine's comparison read, then by its retry.
    // The comparison itself now fails closed — a newer journal is unreadable
    // to this build, so it can never be adopted, let alone stripped.
    _ = try? store.load()

    // Assert: comparison is not adoption. The future journal still cannot be overwritten.
    #expect(throws: (any Error).self) { try store.save(Journal()) }
    #expect(String(decoding: try Data(contentsOf: journalURL), as: UTF8.self) == newer)
  }

  @Test("A writable replacement folder is not adopted as the state folder")
  func aWritableReplacementFolderIsNotAdoptedAsTheStateFolder() throws {
    // Arrange: a replacement whose permissions let others change its recovery record takes the public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: state.path)

    // Act
    #expect(throws: (any Error).self) { try store.save(Journal()) }

    // Assert: the agent did not adopt a folder whose contents another local user could control.
    #expect(FileManager.default.fileExists(atPath: journalURL.path) == false)
  }

  @Test("A pinned folder whose permissions open is no longer usable")
  func aPinnedFolderWhosePermissionsOpenIsNoLongerUsable() throws {
    // Arrange: the same directory inode becomes writable by others after ownership was established.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: state.path)

    // Act
    let descriptor = pinned.duplicateUsableFileDescriptor()

    // Assert: unchanged inodes are not enough once another account may change recovery files.
    #expect(descriptor == nil)
    if let descriptor { close(descriptor) }
    _ = lock
  }

  @Test("A healthy replacement journal is not quarantined for another folder's damaged file")
  func aHealthyReplacementJournalIsNotQuarantinedForAnotherFoldersDamagedFile() throws {
    // Arrange: the damaged file is read in the original folder, then a healthy backup takes the public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    try Data("not a journal".utf8).write(to: journalURL)
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    _ = try? store.load()
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    _ = try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))

    // Act
    let keptAt = store.quarantine()

    // Assert: the healthy replacement is recovery evidence, not the damaged file that was read elsewhere.
    #expect(keptAt == nil)
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
  }

  @Test("A replacement that wins the quarantine race is preserved as recovery evidence")
  func aReplacementThatWinsTheQuarantineRaceIsPreservedAsRecoveryEvidence() throws {
    // Arrange: a damaged journal is read, then a valid backup replaces it exactly before quarantine renames the path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    try Data("not a journal".utf8).write(to: journalURL)
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    let backupJournal = Journal(entries: [backup])
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.nonConformingFloatEncodingStrategy = .convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
    let backupData = try encoder.encode(backupJournal)
    var store: FileJournalStore!
    store = FileJournalStore(
      url: journalURL, pinnedDirectory: pinned, ownershipValidation: { _ in true },
      beforePinnedQuarantineRename: {
        try? backupData.write(to: journalURL)
      })
    #expect(throws: (any Error).self) { try store.load() }

    // Act
    let keptAt = store.quarantine()

    // Assert: the replacement is not hidden as unreadable damage; recovery can still adopt it.
    #expect(keptAt == nil)
    #expect(try store.load().entries.map(\.windowNumber) == [11])
    let names = try FileManager.default.contentsOfDirectory(atPath: state.path)
    #expect(names.contains { $0.hasPrefix("journal.displaced-") && $0.hasSuffix(".json") })
  }

  @Test("An oversized unreadable journal is moved aside without being read into memory")
  func anOversizedUnreadableJournalIsMovedAside() throws {
    // Arrange: damage just beyond recovery's hard input ceiling in the pinned folder.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let oversizedCount = 16 * 1_048_576 + 1
    try Data(repeating: UInt8(ascii: "x"), count: oversizedCount).write(to: journalURL)
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    #expect(throws: (any Error).self) { try store.load() }

    // Act
    let keptAt = store.quarantine()

    // Assert: the file too large to decode is still evidence, moved aside rather than read forever.
    let kept = try #require(keptAt)
    #expect(FileManager.default.fileExists(atPath: journalURL.path) == false)
    let attributes = try FileManager.default.attributesOfItem(atPath: kept)
    #expect(attributes[.size] as? Int == oversizedCount)
  }

  @Test("Pinned settings move to the replacement folder when that folder's lock is free")
  func pinnedSettingsMoveIntoAFreeReplacementFolder() throws {
    // Arrange: as with the journal, one state folder is locked and then replaced at its path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let movedAside = root.appendingPathComponent("state-old")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    var settings = Settings()
    settings.setupCompleted = true
    settings.showHUD = false
    try FileManager.default.moveItem(at: state, to: movedAside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)

    // Act
    try store.save(settings)
    let loaded = store.load()

    // Assert
    #expect(loaded.setupCompleted == true)
    #expect(loaded.showHUD == false)
    #expect(FileManager.default.fileExists(atPath: settingsURL.path))
    #expect(FileManager.default.fileExists(atPath: movedAside.appendingPathComponent("settings.json").path) == false)
  }

  @Test("A settings file arriving during a first save keeps its independent choices")
  func aSettingsFileArrivingDuringAFirstSaveKeepsItsIndependentChoices() throws {
    // Arrange: the agent inspected no settings file at all; the caller's edit
    // touches only the HUD. A backup restore lands its own choices mid-save.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var foreign = Settings()
    foreign.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150, keyOwner: .tool)
    let foreignBytes = try JSONEncoder().encode(foreign)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      beforePinnedSaveWrite: { try? foreignBytes.write(to: settingsURL) })
    var edit = Settings()
    edit.showHUD = false

    // Act
    try store.save(edit)
    let loaded = store.load()

    // Assert: the caller never spoke about apps, so the restored shortcut
    // survives beside the HUD choice.
    #expect(loaded.showHUD == false)
    #expect(loaded.apps["sh.brew.app"]?.step == 150)
    #expect(loaded.apps["sh.brew.app"]?.keyOwner == .tool)
  }

  @Test("A foreign settings file displaced by a merge save is preserved beside the record")
  func aForeignSettingsFileDisplacedByAMergeSaveIsPreservedBesideTheRecord() throws {
    // Arrange: the same mid-save arrival; the merge can still fail after the
    // displacement, so the foreign copy must outlive the first write.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var foreign = Settings()
    foreign.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150)
    let foreignBytes = try JSONEncoder().encode(foreign)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      beforePinnedSaveWrite: { try? foreignBytes.write(to: settingsURL) })
    var edit = Settings()
    edit.showHUD = false

    // Act
    try store.save(edit)

    // Assert: the displaced foreign edit is kept beside the record, not unlinked.
    let names = (try? FileManager.default.contentsOfDirectory(atPath: state.path)) ?? []
    #expect(names.contains { $0.hasPrefix("settings.unreadable") })
  }

  @Test("A settings file deleted during a save is not resurrected by the edit")
  func aSettingsFileDeletedDuringASaveIsNotResurrectedByTheEdit() throws {
    // Arrange: the agent read settings holding an app shortcut; the caller
    // edits only the HUD. The file is deleted — a reset — inside the save.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var original = Settings()
    original.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150, keyOwner: .tool)
    try FileSettingsStore(url: settingsURL).save(original)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      beforePinnedSaveWrite: { try? FileManager.default.removeItem(at: settingsURL) })
    var edit = original
    edit.showHUD = false

    // Act
    try store.save(edit)
    let loaded = store.load()

    // Assert: the reset stands where the edit never spoke — the shortcut is
    // not resurrected — while the HUD choice survives.
    #expect(loaded.showHUD == false)
    #expect(loaded.apps["sh.brew.app"] == nil)
  }

  @Test("A preference edit keeps valid settings restored from a backup")
  func aPreferenceEditKeepsValidSettingsRestoredFromABackup() throws {
    // Arrange: the agent loaded the original settings before a backup restored app choices.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    let original = store.load()
    var restored = original
    restored.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150, keyOwner: .tool)
    try FileSettingsStore(url: settingsURL).save(restored)
    var edited = original
    edited.showHUD = false

    // Act: the edit descends from the original settings, not from the restored backup.
    try store.save(edited)
    let loaded = store.load()

    // Assert: the preference changes and the restored per-app choices both survive.
    #expect(loaded.showHUD == false)
    #expect(loaded.apps["sh.brew.app"]?.step == 150)
    #expect(loaded.apps["sh.brew.app"]?.keyOwner == .tool)
  }

  @Test("A second preference edit keeps settings preserved by the first")
  func aSecondPreferenceEditKeepsSettingsPreservedByTheFirst() throws {
    // Arrange: a backup restored app B after the agent's first read; the agent edits app A twice.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    let original = store.load()
    var restored = original
    restored.apps["sh.backup.app"] = AppSettings(name: "Backup", step: 150, keyOwner: .tool)
    try FileSettingsStore(url: settingsURL).save(restored)
    var firstEdit = original
    firstEdit.showHUD = false
    try store.save(firstEdit)
    var secondEdit = firstEdit
    secondEdit.pointerSpeedCompensation = false

    // Act: the second edit still descends from the caller's pre-merge settings.
    try store.save(secondEdit)
    let loaded = store.load()

    // Assert: the intervening backup and both independent edits survive.
    #expect(loaded.showHUD == false)
    #expect(loaded.pointerSpeedCompensation == false)
    #expect(loaded.apps["sh.backup.app"]?.step == 150)
    #expect(loaded.apps["sh.backup.app"]?.keyOwner == .tool)
  }

  @Test("A first edit to a restored app merges the app's restored fields")
  func aFirstEditToARestoredAppMergesTheAppsRestoredFields() throws {
    // Arrange: the backup restored a shortcut choice for an app the agent had not seen at load.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    let original = store.load()
    var restored = original
    restored.apps["sh.brew.app"] = AppSettings(name: "Homebrew", keyOwner: .tool, takeoverNoticeShown: true)
    try FileSettingsStore(url: settingsURL).save(restored)
    var edited = original
    edited.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150)

    // Act: the agent independently changes only the app's zoom step.
    try store.save(edited)
    let loaded = store.load()

    // Assert: the new step and the restored shortcut ownership both survive.
    #expect(loaded.apps["sh.brew.app"]?.step == 150)
    #expect(loaded.apps["sh.brew.app"]?.keyOwner == .tool)
    #expect(loaded.apps["sh.brew.app"]?.takeoverNoticeShown == true)
  }

  @Test("A failed oversized edit keeps valid legacy settings in place")
  func aFailedOversizedEditKeepsValidLegacySettingsInPlace() throws {
    // Arrange: an affected writer left valid oversized settings that recovery can still read.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var settings = Settings()
    for index in 0..<9000 {
      settings.apps["example.item-\(index)"] = AppSettings(name: "An application with a fairly long visible name \(index)", step: 150)
    }
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let bytes = try encoder.encode(settings)
    #expect(bytes.count > 1_048_576)
    try bytes.write(to: settingsURL)
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    var edited = store.load()
    #expect(edited.apps.count == 9000)
    edited.showHUD = false

    // Act: the edit is still too large for the normal reader, so the save must refuse it.
    let result = Result { try store.save(edited) }

    // Assert: the valid active file was not moved away before the refusal.
    #expect(throws: (any Error).self) { try result.get() }
    #expect(FileManager.default.fileExists(atPath: settingsURL.path))
    #expect(store.load().apps.count == 9000)
  }

  @Test("An edit after a transient settings read failure keeps the recovered preferences")
  func anEditAfterATransientSettingsReadFailureKeepsTheRecoveredPreferences() throws {
    // Arrange: the caller saw defaults while the file was unreadable; the file is readable by the save.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var restored = Settings()
    restored.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150, keyOwner: .tool)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(restored).write(to: settingsURL)
    #expect(chmod(settingsURL.path, 0o000) == 0)
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    let shown = store.load()
    #expect(shown.apps.isEmpty)
    #expect(chmod(settingsURL.path, 0o600) == 0)
    var edited = shown
    edited.showHUD = false

    // Act: the caller changes only the HUD preference in the settings it actually saw.
    try store.save(edited)
    let loaded = store.load()

    // Assert: the recovered app choices are not mistaken for intentional deletions.
    #expect(loaded.showHUD == false)
    #expect(loaded.apps["sh.brew.app"]?.step == 150)
    #expect(loaded.apps["sh.brew.app"]?.keyOwner == .tool)
  }

  @Test("Settings too large to read back are not written")
  func settingsTooLargeToReadBackAreNotWritten() throws {
    // Arrange: enough per-app settings cross the state-file ceiling.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    var settings = Settings()
    for index in 0..<9000 {
      settings.apps["example.item-\(index)"] = AppSettings(name: "An application with a fairly long visible name \(index)", step: 150)
    }

    // Act
    let result = Result { try store.save(settings) }

    // Assert: a write its own reader would reject is refused before it replaces valid settings.
    #expect(throws: (any Error).self) { try result.get() }
    #expect(FileManager.default.fileExists(atPath: settingsURL.path) == false)
  }

  @Test("Valid oversized settings written by an affected version are recovered")
  func validOversizedSettingsWrittenByAnAffectedVersionAreRecovered() throws {
    // Arrange: an affected writer left valid settings beyond the normal input ceiling.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var settings = Settings()
    for index in 0..<9000 {
      settings.apps["example.item-\(index)"] = AppSettings(name: "An application with a fairly long visible name \(index)", step: 150)
    }
    let bytes = try JSONEncoder().encode(settings)
    try bytes.write(to: settingsURL)
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)

    // Act
    let loaded = store.load()

    // Assert
    #expect(bytes.count > 1_048_576)
    #expect(loaded.step(for: "example.item-8999") == 150)
  }

  @Test("A settings file replaced during inspection is not overwritten from a stale answer")
  func aSettingsFileReplacedDuringInspectionIsNotOverwrittenFromAStaleAnswer() throws {
    // Arrange: inspection reads this version's file in the original folder. Before
    // the write, a backup with a newer schema takes the public state path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let older = #"{"schema":1,"showHUD":true}"#
    let newer = #"{"schema":2,"showHUD":false,"somethingNew":"kept"}"#
    try Data(older.utf8).write(to: settingsURL)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      beforePinnedSaveWrite: {
        try? FileManager.default.moveItem(at: state, to: aside)
        try? FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
        try? Data(newer.utf8).write(to: settingsURL)
      })

    // Act: the write starts with the stale inspection answer.
    let first = Result { try store.save(Settings()) }

    // Assert: the newer replacement is not overwritten on the strength of that answer.
    #expect(throws: (any Error).self) { try first.get() }
    #expect(try String(contentsOf: settingsURL, encoding: .utf8) == newer)

    // A stable retry inspects the replacement itself and preserves what it cannot write back.
    try store.save(Settings())
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == newer)
  }

  @Test("A settings file replaced in place during inspection is preserved")
  func aSettingsFileReplacedInPlaceDuringInspectionIsPreserved() throws {
    // Arrange: inspection reads this version's file. Before the write, a backup
    // replaces only `settings.json` in the same directory with a newer schema.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let older = #"{"schema":1,"showHUD":true}"#
    let newer = #"{"schema":2,"showHUD":false,"somethingNew":"kept"}"#
    try Data(older.utf8).write(to: settingsURL)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      beforePinnedSaveWrite: {
        try? Data(newer.utf8).write(to: settingsURL)
      })

    // Act
    try store.save(Settings())

    // Assert: the exact displaced file, not the stale inspection answer, is preserved.
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == newer)
  }

  @Test("A failed settings backup replacement keeps the older backup")
  func aFailedSettingsBackupReplacementKeepsTheOlderBackup() throws {
    // Arrange: the current file is unreadable, and an older recovery copy already exists.
    struct DiskFull: Error {}
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned) {
    } writeUnreadablePreservation: { _, _, _ in
      throw DiskFull()
    }
    let older = "the only recovery copy"
    try Data(older.utf8).write(to: store.unreadableURL)
    try Data("{ this is not settings".utf8).write(to: settingsURL)

    // Act: staging the replacement backup fails.
    let result = Result { try store.save(Settings()) }

    // Assert: the failure did not delete the only recovery copy first.
    #expect(throws: DiskFull.self) { try result.get() }
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == older)
  }

  @Test("A preference edit does not resurrect an intervening per-app reset")
  func aPreferenceEditDoesNotResurrectAnInterveningPerAppReset() throws {
    // Arrange: the agent loaded 175%, then the disk entry was reset before a key-owner edit.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var original = Settings()
    original.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 175)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(original).write(to: settingsURL)
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    let loadedOriginal = store.load()
    var reset = original
    reset.apps["sh.brew.app"] = nil
    try encoder.encode(reset).write(to: settingsURL)
    var edited = loadedOriginal
    edited.apps["sh.brew.app"]?.keyOwner = .tool

    // Act
    try store.save(edited)
    let loaded = store.load()

    // Assert: the key-owner edit survives, but the intervening zoom reset is not undone.
    #expect(loaded.apps["sh.brew.app"]?.keyOwner == .tool)
    #expect(loaded.apps["sh.brew.app"]?.step == 100)
  }

  @Test("A settings file removed as a reset is not recreated with stale preferences")
  func aSettingsFileRemovedAsAResetIsNotRecreatedWithStalePreferences() throws {
    // Arrange: the running agent loaded preferences, then the whole file was removed.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var original = Settings(setupCompleted: true)
    original.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    try encoder.encode(original).write(to: settingsURL)
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    var edited = store.load()
    try FileManager.default.removeItem(at: settingsURL)
    edited.showHUD = false

    // Act: the caller changes only the HUD preference after the reset.
    try store.save(edited)
    let loaded = store.load()

    // Assert: the caller's edit survives, while the deleted file's unrelated preferences stay reset.
    #expect(loaded.showHUD == false)
    #expect(loaded.apps.isEmpty)
    #expect(loaded.setupCompleted == false)
  }

  @Test("Valid settings restored over an unreadable file during a save are merged, not filed away as debris")
  func validSettingsRestoredOverAnUnreadableFileDuringASaveAreMerged() throws {
    // Arrange: the file is unreadable when the save inspects it; a backup
    // restores valid settings before the preservation rename captures the path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    try Data("{ not settings".utf8).write(to: settingsURL)
    var restored = Settings()
    restored.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let restoredBytes = try encoder.encode(restored)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      afterPinnedInspection: { try? restoredBytes.write(to: settingsURL) })
    var edit = Settings()
    edit.showHUD = false

    // Act
    try store.save(edit)
    let loaded = store.load()

    // Assert: the restored shortcut is merged into what is written — the save
    // does not answer over preferences it filed away.
    #expect(loaded.apps["sh.brew.app"]?.step == 150)
    #expect(loaded.showHUD == false)
  }

  @Test("A settings file deleted during the foreign-merge write is answered with the edit onto defaults")
  func aSettingsFileDeletedDuringTheForeignMergeWriteIsAnsweredWithTheEditOntoDefaults() throws {
    // Arrange: a foreign edit arrives inside the save; before the merge write
    // that settles it, the file is deleted — an intervening reset.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    var foreign = Settings()
    foreign.apps["sh.brew.app"] = AppSettings(name: "Homebrew", step: 150)
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let foreignBytes = try encoder.encode(foreign)
    let store = FileSettingsStore(
      url: settingsURL, pinnedDirectory: pinned,
      beforePinnedSaveWrite: { try? foreignBytes.write(to: settingsURL) },
      beforeMergeWrite: { try? FileManager.default.removeItem(at: settingsURL) })
    var edit = Settings()
    edit.showHUD = false

    // Act
    try store.save(edit)
    let loaded = store.load()

    // Assert: the reset stands where the edit never spoke — the foreign
    // shortcut is not resurrected — while the caller's choice survives.
    #expect(loaded.showHUD == false)
    #expect(loaded.apps["sh.brew.app"] == nil)
  }

  @Test("A settings retry keeps the backup whose preservation already finished")
  func aSettingsRetryKeepsTheBackupWhosePreservationAlreadyFinished() throws {
    // Arrange: the first save moved the unreadable file aside, and its own write
    // failed before a replacement existed. The retry starts in exactly that state.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lock = try #require(try FileLock.take(url: state.appendingPathComponent("agent.lock")))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let settingsURL = state.appendingPathComponent("settings.json")
    let damaged = "{ this is not settings"
    try Data(damaged.utf8).write(to: settingsURL)
    let store = FileSettingsStore(url: settingsURL, pinnedDirectory: pinned)
    _ = store.load()
    try FileManager.default.moveItem(at: settingsURL, to: store.unreadableURL)

    // Act
    try store.save(Settings())

    // Assert: the completed preservation step is not repeated by deleting its only result.
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == damaged)
    #expect(FileManager.default.fileExists(atPath: settingsURL.path))
  }

  @Test("On a disk that takes no write, a journal that names nothing any more is removed, and reads as empty")
  func anEmptyJournalIsSaidByNoFile() throws {
    // Arrange: the journal file names one window. From now on the disk is full: no new file can be written.
    struct DiskFull: Error {}
    let url = temporaryFolder().appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: url).save(Journal(entries: [entry]))
    let store = FileJournalStore(url: url) { _, _ in throw DiskFull() }

    // Act: every window is back, and the journal that names none is saved.
    try store.save(Journal())
    let existsAfterwards = FileManager.default.fileExists(atPath: url.path)
    let loaded = try store.load()

    // Assert
    #expect(existsAfterwards == false)
    #expect(loaded.entries.isEmpty)
  }

  @Test("On a disk that takes no write, a journal that still names a window keeps its file and says that it was not saved")
  func aJournalThatNamesAWindowIsNeverRemoved() throws {
    // Arrange: as above, with two windows on record. One is put back, and the journal with the other is saved.
    struct DiskFull: Error {}
    let url = temporaryFolder().appendingPathComponent("journal.json")
    func entry(window: WindowID) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
        stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    try FileJournalStore(url: url).save(Journal(entries: [entry(window: 11), entry(window: 12)]))
    let store = FileJournalStore(url: url) { _, _ in throw DiskFull() }

    // Act / Assert
    #expect(throws: DiskFull.self) { try store.save(Journal(entries: [entry(window: 12)])) }
    #expect(try store.load().entries.map(\.windowNumber) == [11, 12])
  }

  @Test("A journal in a folder that cannot be entered any more is not taken for removed: it still says that it was not saved")
  func aJournalOutOfReachIsNotTakenForRemoved() throws {
    // Arrange: the journal file names one window. Then its folder loses the right to be entered, and no write goes through.
    struct NoWrite: Error {}
    let folder = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    let url = folder.appendingPathComponent("journal.json")
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: url).save(Journal(entries: [entry]))
    #expect(chmod(folder.path, 0o600) == 0)
    defer { chmod(folder.path, 0o700) }
    let store = FileJournalStore(url: url) { _, _ in throw NoWrite() }

    // Act: every window is back, and the journal that names none is saved.
    let saved = Result { try store.save(Journal()) }
    chmod(folder.path, 0o700)
    let stillOnFile = try FileJournalStore(url: url).load().entries.map(\.windowNumber)

    // Assert: the old record stands, so the save must not pass for one that went through.
    #expect(throws: NoWrite.self) { try saved.get() }
    #expect(stillOnFile == [11])
  }

  @Test("A folder that sits where the journal file belongs is never emptied")
  func aFolderInTheJournalsPlaceIsLeftAlone() throws {
    // Arrange: somebody made a folder with the journal's name, and put a file into it. No write goes through.
    struct NoWrite: Error {}
    let url = temporaryFolder().appendingPathComponent("journal.json")
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    let kept = url.appendingPathComponent("notes.txt")
    try Data("mine".utf8).write(to: kept)
    let store = FileJournalStore(url: url) { _, _ in throw NoWrite() }

    // Act
    let saved = Result { try store.save(Journal()) }

    // Assert
    #expect(throws: NoWrite.self) { try saved.get() }
    #expect(try String(contentsOf: kept, encoding: .utf8) == "mine")
  }

  @Test("On a disk that takes no write, a journal that names nothing needs no file to begin with")
  func anEmptyJournalNeedsNoFile() throws {
    // Arrange: no journal file was ever written, and no write goes through.
    struct NoWrite: Error {}
    let url = temporaryFolder().appendingPathComponent("journal.json")
    let store = FileJournalStore(url: url) { _, _ in throw NoWrite() }

    // Act
    let saved = Result { try store.save(Journal()) }

    // Assert: no file says the same as an empty journal.
    #expect(throws: Never.self) { try saved.get() }
    #expect(FileManager.default.fileExists(atPath: url.path) == false)
  }

  @Test("The journal's store tells a state folder that went away from one that only has no journal file in it")
  func theStoreTellsAFolderThatWentAwayFromAMissingFile() throws {
    // Arrange: a state folder without a journal file, a journal in a folder that is gone, as one on a volume
    // that went away, and a journal whose folder's place holds a file.
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let present = FileJournalStore(url: folder.appendingPathComponent("journal.json"))
    let away = FileJournalStore(url: folder.appendingPathComponent("volume-that-went-away/journal.json"))
    try Data("x".utf8).write(to: folder.appendingPathComponent("a-file"))
    let behindAFile = FileJournalStore(url: folder.appendingPathComponent("a-file/journal.json"))

    // Act
    let reachable = [present.folderIsReachable, away.folderIsReachable, behindAFile.folderIsReachable]
    let readAsEmpty = [try present.load().entries.isEmpty, try away.load().entries.isEmpty]

    // Assert: the first two read as "no file", and only the first one is in a folder that is there.
    #expect(reachable == [true, false, false])
    #expect(readAsEmpty == [true, true])
  }

  // Value: protects=a state folder that is a link to a folder counts as there, and a link to nothing does not;
  // fails_when=the folder is looked at without following a link (lstat in place of stat);
  // why_new=the store test covers a folder that is absent and a file in its place, not a link; seam=none;
  // no_claim=a link to a folder on another volume (a link inside the temporary folder stands in)
  @Test("A state folder that is a link to a folder is there, and a link that leads nowhere is not")
  func aLinkedStateFolderIsReachable() throws {
    // Arrange: a journal's place behind a link to a folder, and one behind a link to a place where nothing is.
    let folder = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: folder) }
    let target = folder.appendingPathComponent("state-folder")
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false)
    let link = folder.appendingPathComponent("link-to-the-state-folder")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
    let brokenLink = folder.appendingPathComponent("link-to-nothing")
    try FileManager.default.createSymbolicLink(at: brokenLink, withDestinationURL: folder.appendingPathComponent("nothing-is-here"))
    let throughTheLink = FileJournalStore(url: link.appendingPathComponent("journal.json"))
    let throughTheBrokenLink = FileJournalStore(url: brokenLink.appendingPathComponent("journal.json"))

    // Act
    let reachable = [throughTheLink.folderIsReachable, throughTheBrokenLink.folderIsReachable]

    // Assert: the system follows the link, as it does for every program that opens the file.
    #expect(reachable == [true, false])
  }

  @Test("One frame that is not a number does not stop the journal from being written and read")
  func aNumberThatIsNoneDoesNotStopTheJournal() throws {
    // Arrange: two entries. The frame the first window took on its level is not a number.
    let url = temporaryFolder().appendingPathComponent("journal.json")
    let store = FileJournalStore(url: url)
    func entry(window: WindowID, zoomed: CGRect) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632), percent: 125,
        zoomedFrame: zoomed, stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let odd = entry(window: 11, zoomed: CGRect(x: CGFloat.nan, y: CGFloat.infinity, width: 720, height: 505))
    let sound = entry(window: 12, zoomed: CGRect(x: 10176, y: 2184, width: 720, height: 505))

    // Act
    try store.save(Journal(entries: [odd, sound]))
    let loaded = try store.load()

    // Assert: both entries are back, the sound one as it was.
    #expect(loaded.entries.map(\.windowNumber) == [11, 12])
    #expect(loaded.entries[1] == sound)
    #expect(loaded.entries[0].zoomedFrame?.minX.isNaN == true)
    #expect(loaded.entries[0].zoomedFrame?.size == CGSize(width: 720, height: 505))
  }

  @Test("Reading a journal that cannot be read changes nothing, so the second reader sees the damage too")
  func readingADamagedJournalHasNoSideEffect() throws {
    // Arrange
    let folder = temporaryFolder()
    let url = folder.appendingPathComponent("journal.json")
    try Data("{ this is not a journal".utf8).write(to: url)
    let store = FileJournalStore(url: url)

    // Act
    var failures: [JournalError] = []
    for _ in 1...2 {
      do {
        _ = try store.load()
      } catch let error as JournalError {
        failures.append(error)
      }
    }

    // Assert
    #expect(failures == [.unreadable(path: url.path), .unreadable(path: url.path)])
    #expect(try String(contentsOf: url, encoding: .utf8) == "{ this is not a journal")
  }

  @Test("A journal that cannot be read is kept aside for a person to look at, not deleted")
  func anUnreadableJournalIsKept() throws {
    // Arrange
    let folder = temporaryFolder()
    let url = folder.appendingPathComponent("journal.json")
    try Data("{ this is not a journal".utf8).write(to: url)
    let store = FileJournalStore(url: url)

    // Act
    let keptAt = store.quarantine()

    // Assert
    let kept = try #require(keptAt)
    #expect(try String(contentsOfFile: kept, encoding: .utf8) == "{ this is not a journal")
    #expect(FileManager.default.fileExists(atPath: url.path) == false)
    #expect(try store.load() == Journal())
  }

  @Test("An engine that finds an unreadable journal moves it aside once and says where it kept it")
  func theEngineReportsAnUnreadableJournal() {
    // Arrange
    let world = World()
    world.journal.loadError = JournalError.unreadable(path: "/tmp/journal.json")
    world.journal.quarantinedTo = "/tmp/journal.unreadable-1.json"

    // Act
    let engine = world.makeEngine()

    // Assert
    #expect(engine.startupFailure?.code == .partialRestore)
    #expect(engine.startupFailure?.what == "the record of moved windows could not be read; it was kept at /tmp/journal.unreadable-1.json")
    #expect(
      engine.startupFailure?.leftChanged
        == "windows that were zoomed are brought back onto the screen; one may still have its zoomed size, because the real sizes were in the record")
    #expect(world.journal.quarantines == 1)
  }

  @Test("A restore report that travels to the command line carries no window title")
  func anEncodedRestoreReportCarriesNoWindowTitle() throws {
    // Arrange
    let report = RestoreReport(
      restored: 2, missing: [RestoreReport.Missing(appName: "Numbers", bundleID: "com.apple.iWork.Numbers", title: "Salary 2026.numbers")])
    let reply = ControlReply(exitCode: 1, restore: report)

    // Act
    let encoded = CLIRenderer.json(reply)
    let decoded = try JSONDecoder().decode(ControlReply.self, from: Data(encoded.utf8))

    // Assert
    #expect(encoded.contains("Salary") == false)
    #expect(decoded.restore == RestoreReport(restored: 2, missing: [RestoreReport.Missing(appName: "Numbers", bundleID: "com.apple.iWork.Numbers", title: "")]))
  }

  @Test("The keeper refuses a display whose numbers would stop it: negative, not a number, or far too large")
  func theKeeperChecksNumbersBeforeItUsesThem() {
    // Arrange
    let negative = KeeperRequest.resizeDisplay(id: 7, width: -1, height: 900, refreshRate: 60, originX: 0, originY: 0)
    let notANumber = KeeperRequest.placeDisplays([DisplayOrigin(id: 7, x: .nan, y: 0)])
    let tooLarge = KeeperRequest.createDisplay(
      DisplaySpec(width: 1382, height: 897, refreshRate: 60, originX: 1728, originY: 1117, serial: 1, name: "multi-scale", maxWidth: 5_000_000_000))
    let usable = KeeperRequest.createDisplay(
      DisplaySpec(width: 1382, height: 897, refreshRate: 120, originX: 1728, originY: 1117, serial: 1, name: "multi-scale", maxWidth: 3456, maxHeight: 2234))

    // Act
    let problems = [negative, notANumber, tooLarge, usable].map { KeeperPolicy.problem(with: $0) }

    // Assert
    #expect(
      problems == [
        "a display cannot be -1x900 points",
        "a display cannot be placed at one of the given origins",
        "a display of 1382x897 points (at most 5000000000x897) cannot be made",
        nil,
      ])
  }

  // Value: protects=the keeper refuses a refresh rate or origin that would stop it, also inside a batch; fails_when=the rate check
  // or the per-spec check of createDisplays is removed; why_new=the existing test covers sizes and placeDisplays only;
  // seam=none; no_claim=the keeper process answering .failed over its socket (policy only)
  @Test("The keeper refuses a refresh rate it cannot use, and one bad display in a batch refuses the batch")
  func theKeeperChecksRatesAndBatches() {
    // Arrange
    let zeroRate = KeeperRequest.createDisplay(
      DisplaySpec(width: 1382, height: 897, refreshRate: 0, originX: 1728, originY: 1117, serial: 1, name: "multi-scale"))
    let nanRate = KeeperRequest.resizeDisplay(id: 7, width: 1382, height: 897, refreshRate: .nan, originX: 0, originY: 0)
    let batch = KeeperRequest.createDisplays([
      DisplaySpec(width: 1382, height: 897, refreshRate: 120, originX: 1728, originY: 1117, serial: 1, name: "multi-scale"),
      DisplaySpec(width: 1382, height: 897, refreshRate: 120, originX: .infinity, originY: 0, serial: 2, name: "multi-scale"),
    ])

    // Act
    let problems = [zeroRate, nanRate, batch].map { KeeperPolicy.problem(with: $0) }

    // Assert
    #expect(
      problems == [
        "a refresh rate of 0.0 cannot be used",
        "a refresh rate of nan cannot be used",
        "a display cannot be placed at (inf, 0.0)",
      ])
  }

  @Test("The keeper refuses an agent whose process number would make its watchdog end a group of processes, or every one")
  func theKeeperRefusesAnAgentNumberThatIsNoProcess() {
    // Arrange: 0 and negative numbers name process groups to kill(2), down to every process of the user; 1 is launchd.
    let everything = KeeperRequest.hello(role: .agent, pid: -1)
    let ownGroup = KeeperRequest.hello(role: .agent, pid: 0)
    let launchd = KeeperRequest.hello(role: .agent, pid: 1)
    let agent = KeeperRequest.hello(role: .agent, pid: 4242)
    let restore = KeeperRequest.hello(role: .restore, pid: 0)

    // Act
    let problems = [everything, ownGroup, launchd, agent, restore].map { KeeperPolicy.problem(with: $0) }

    // Assert: restore-only mode is never sent a signal, so its number is not judged.
    #expect(
      problems == [
        "an agent cannot have the process number -1",
        "an agent cannot have the process number 0",
        "an agent cannot have the process number 1",
        nil,
        nil,
      ])
  }

  @Test("A label on the accent colour is white where white can be read, and dark on Yellow, Orange and Green")
  func theLabelIsWhiteWhereWhiteCanBeRead() {
    // Arrange: the system's accent colours in sRGB. White on them has a contrast of 1.5, 2.2 and 2.2 to 1 on the
    // first three, and of 4.0, 3.6, 3.6 and 3.3 on the others.
    let yellow = (red: 1.0, green: 0.8, blue: 0.0)
    let orange = (red: 1.0, green: 0.584, blue: 0.0)
    let green = (red: 0.204, green: 0.78, blue: 0.349)
    let blue = (red: 0.0, green: 0.478, blue: 1.0)
    let red = (red: 1.0, green: 0.231, blue: 0.188)
    let pink = (red: 1.0, green: 0.176, blue: 0.333)
    let graphite = (red: 0.557, green: 0.557, blue: 0.576)

    // Act
    let dark = [yellow, orange, green, blue, red, pink, graphite].map {
      ContrastRule.prefersDarkLabel(red: $0.red, green: $0.green, blue: $0.blue)
    }

    // Assert
    #expect(dark == [true, true, true, false, false, false, false])
  }

  @Test("The contrast of two luminances is 21 to 1 between black and white and 1 to 1 between equals")
  func contrastFollowsTheWCAGFormula() {
    // Arrange
    let white = 1.0
    let black = 0.0

    // Act
    let extremes = ContrastRule.contrast(white, black)
    let reversed = ContrastRule.contrast(black, white)
    let equals = ContrastRule.contrast(0.4, 0.4)

    // Assert
    #expect(extremes == 21)
    #expect(reversed == 21)
    #expect(equals == 1)
  }

  @Test("Only one process can hold the lock; it is free again when the holder lets go")
  func theLockIsExclusive() throws {
    // Arrange
    let url = temporaryFolder().appendingPathComponent("agent.lock")
    var first = try FileLock.take(url: url)

    // Act
    let secondWhileHeld = try FileLock.take(url: url)
    first = nil
    let secondAfterRelease = try takeOnceFree(url)

    // Assert
    #expect(secondWhileHeld == nil)
    #expect(secondAfterRelease != nil)
    _ = first
  }

  @Test("The first lock is not taken in a state folder that others may write")
  func theFirstLockIsNotTakenInAWritableStateFolder() throws {
    // Arrange: recovery files in this folder would be under another local account's control.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: state.path)

    // Act / Assert
    #expect(throws: (any Error).self) { try FileLock.take(url: state.appendingPathComponent("agent.lock")) }
  }

  @Test("A replaced lock file does not prove that the pinned folder is still owned")
  func aReplacedLockFileDoesNotProvePinnedOwnership() throws {
    // Arrange: the process holds the original lock's inode. A backup restored over
    // the folder replaces the named file, so another process can lock that new file.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lockURL = state.appendingPathComponent("agent.lock")
    let lock = try #require(try FileLock.take(url: lockURL))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    try FileManager.default.removeItem(at: lockURL)
    let secondLock = try #require(try FileLock.take(url: lockURL))

    // Act
    let descriptor = withExtendedLifetime(secondLock) {
      pinned.duplicateUsableFileDescriptor()
    }

    // Assert: both processes must never believe they own the same state folder.
    #expect(descriptor == nil)
    _ = lock
  }

  @Test("The original lock can return without locking its owner out")
  func theOriginalLockCanReturnWithoutLockingItsOwnerOut() throws {
    // Arrange: the original lock inode is kept by a hard link, then the public name is replaced.
    let state = temporaryFolder().appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let lockURL = state.appendingPathComponent("agent.lock")
    let originalAside = state.appendingPathComponent("agent-original.lock")
    let lock = try #require(try FileLock.take(url: lockURL))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    try FileManager.default.linkItem(at: lockURL, to: originalAside)
    try FileManager.default.removeItem(at: lockURL)
    FileManager.default.createFile(atPath: lockURL.path, contents: Data())

    // The pinned directory adopts the replacement lock while its inode owns the name.
    let rebound = try #require(pinned.duplicateUsableFileDescriptor())
    close(rebound)

    // Act: the original inode returns to the public lock name in the same directory.
    try FileManager.default.removeItem(at: lockURL)
    try FileManager.default.moveItem(at: originalAside, to: lockURL)
    let descriptor = pinned.duplicateUsableFileDescriptor()

    // Assert: the owner recognizes the lock it already holds instead of contending with itself.
    #expect(descriptor != nil)
    if let descriptor { close(descriptor) }
    _ = lock
  }

  @Test("A second stable owner cannot take a replaced agent lock")
  func aSecondStableOwnerCannotTakeAReplacedAgentLock() throws {
    // Arrange: the first owner holds the installation-wide ownership lock. A backup
    // replaces only the inner agent.lock inode, which a file-only lock would miss.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let ownership = root.appendingPathComponent("ownership.lock")
    let lockURL = state.appendingPathComponent("agent.lock")
    let first = try #require(try FileLock.take(url: lockURL, ownershipLockURL: ownership))
    try FileManager.default.removeItem(at: lockURL)

    // Act
    let second = try FileLock.take(url: lockURL, ownershipLockURL: ownership)

    // Assert: the new inner inode is free, but the installation already has an owner.
    #expect(second == nil)
    _ = first
  }

  @Test("A replaced state folder does not give a second stable owner control")
  func aReplacedStateFolderDoesNotGiveASecondStableOwnerControl() throws {
    // Arrange: the live owner keeps the installation-wide lock while the whole
    // state directory is moved aside and a backup takes its public path.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    let aside = root.appendingPathComponent("state-aside")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let ownership = root.appendingPathComponent("ownership.lock")
    let lockURL = state.appendingPathComponent("agent.lock")
    let first = try #require(try FileLock.take(url: lockURL, ownershipLockURL: ownership))
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)

    // Act
    let second = try FileLock.take(url: lockURL, ownershipLockURL: ownership)

    // Assert: a fresh inner lock in the backup is not ownership of this installation.
    #expect(second == nil)
    _ = first
  }

  @Test("A replaced agent lock is reacquired once its temporary holder lets go")
  func aReplacedAgentLockIsReacquiredOnceItsTemporaryHolderLetsGo() throws {
    // Arrange: the owner keeps the installation-wide lock while a legacy holder
    // briefly owns the replacement inner lock. The restored journal is recovery evidence.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let ownership = root.appendingPathComponent("ownership.lock")
    let lockURL = state.appendingPathComponent("agent.lock")
    let lock = try #require(try FileLock.take(url: lockURL, ownershipLockURL: ownership))
    let pinned = try #require(PinnedStateDirectory(lock: lock, url: state))
    let journalURL = state.appendingPathComponent("journal.json")
    let store = FileJournalStore(url: journalURL, pinnedDirectory: pinned)
    try FileManager.default.removeItem(at: lockURL)
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 220, y: 225, width: 900, height: 632),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    try FileJournalStore(url: journalURL).save(Journal(entries: [backup]))
    var legacyHolder = try FileLock.take(url: lockURL)
    withExtendedLifetime(legacyHolder) {
      #expect(pinned.duplicateUsableFileDescriptor() == nil)
    }

    // Act: the legacy holder ends, and the owner writes again.
    legacyHolder = nil
    var written: Journal?
    for _ in 0..<100 where written == nil {
      written = try? store.save(Journal())
      if written == nil { usleep(10_000) }
    }

    // Assert: the free replacement lock is acquired, and the backup is not overwritten.
    #expect(written?.entries.map(\.windowNumber) == [11])
    #expect(try FileJournalStore(url: journalURL).load().entries.map(\.windowNumber) == [11])
    #expect(try FileLock.take(url: lockURL) == nil)
    _ = lock
  }

  @Test("A pipe at the state folder's path does not hang the first lock")
  func aPipeAtTheStateFolderPathDoesNotHangTheFirstLock() throws {
    // Arrange: a pipe with no writer where the state folder should be. Opening it
    // for reading without a directory-only flag would wait for a writer forever.
    let root = temporaryFolder()
    let state = root.appendingPathComponent("state")
    #expect(mkfifo(state.path, 0o600) == 0)
    let url = state.appendingPathComponent("agent.lock")
    let answered = DispatchSemaphore(value: 0)
    var result: Result<FileLock?, Error>?

    // Act
    DispatchQueue.global().async {
      result = Result { try FileLock.take(url: url) }
      answered.signal()
    }

    // Assert: the unusable path is reported at once instead of suspending startup.
    #expect(answered.wait(timeout: .now() + 5) == .success)
    #expect(throws: (any Error).self) { try result?.get() }
  }

  @Test("Whether a process holds a lock can be asked without keeping the lock")
  func aLockCanBeAskedAbout() throws {
    // Arrange: a lock that is held, and a folder where nobody ever took one.
    let url = temporaryFolder().appendingPathComponent("keeper.lock")
    var holder = try FileLock.take(url: url)
    let never = temporaryFolder().appendingPathComponent("keeper.lock")

    // Act
    let whileHeld = FileLock.isHeld(url: url)
    holder = nil
    // Asked for up to a second: a program that another test starts holds a
    // copy of the lock for an instant (see `takeOnceFree`).
    var afterRelease = FileLock.isHeld(url: url)
    for _ in 0..<100 where afterRelease != false {
      usleep(10_000)
      afterRelease = FileLock.isHeld(url: url)
    }
    let takenAfterAsking = try takeOnceFree(url)
    let neverTaken = FileLock.isHeld(url: never)

    // Assert: asking leaves the lock free for the next one who wants it, and makes no file.
    #expect(whileHeld == true)
    #expect(afterRelease == false)
    #expect(takenAfterAsking != nil)
    #expect(neverTaken == false)
    #expect(!FileManager.default.fileExists(atPath: never.path))
    _ = holder
  }

  @Test("Asking whether a lock is held never keeps a new holder out")
  func askingWhetherALockIsHeldNeverKeepsANewHolderOut() throws {
    // Arrange: an existing lock file, probed again and again as a status command would.
    let url = temporaryFolder().appendingPathComponent("agent.lock")
    withExtendedLifetime(try #require(try FileLock.take(url: url))) {}
    let group = DispatchGroup()
    let queue = DispatchQueue(label: "lock-probes", attributes: .concurrent)
    let stateLock = NSLock()
    var probing = true
    func shouldProbe() -> Bool {
      stateLock.lock()
      defer { stateLock.unlock() }
      return probing
    }
    func stopProbing() {
      stateLock.lock()
      probing = false
      stateLock.unlock()
    }
    for _ in 0..<8 {
      group.enter()
      queue.async {
        while shouldProbe() { _ = FileLock.isHeld(url: url) }
        group.leave()
      }
    }
    defer {
      stopProbing()
      #expect(group.wait(timeout: .now() + 5) == .success)
    }

    // Act: a starting agent asks for the lock while the probes run.
    var missed = 0
    for _ in 0..<200 {
      if let taken = try FileLock.take(url: url) {
        _ = taken
      } else {
        missed += 1
      }
    }
    stopProbing()

    // Assert: a probe is a question, never an owner, so startup is never turned away.
    #expect(missed == 0)
  }

  @Test("A child process that outlives the holder does not keep the lock held")
  func theLockIsNotInheritedByAChild() throws {
    // Arrange: take the lock, then start a child the way the agent starts
    // the keeper, without asking for any descriptor to be closed.
    let url = temporaryFolder().appendingPathComponent("agent.lock")
    var holder = try FileLock.take(url: url)
    var child: pid_t = 0
    let arguments: [UnsafeMutablePointer<CChar>?] = [strdup("/bin/sleep"), strdup("5"), nil]
    defer { for argument in arguments { free(argument) } }
    // Only a child that exists is ended afterwards: the process number 0
    // would mean every process of this test run.
    try #require(posix_spawn(&child, "/bin/sleep", nil, nil, arguments, nil) == 0)
    try #require(child > 0)
    defer {
      kill(child, SIGKILL)
      var status: Int32 = 0
      waitpid(child, &status, 0)
    }

    // Act: the holder goes away while the child lives on.
    holder = nil
    let next = try takeOnceFree(url)

    // Assert
    #expect(next != nil)
    _ = holder
  }

  @Test("A request sent over the local socket arrives, and the reply comes back")
  func aRequestCrossesTheSocket() throws {
    // Arrange: a socket address holds at most 103 bytes, so the folder is a short one.
    let folder = "/tmp/ms-test-\(UUID().uuidString.prefix(8))"
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let path = folder + "/agent.sock"
    let listener = try UnixSocket.listen(at: path)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
    }
    let server = Thread {
      guard let connection = UnixSocket.accept(on: listener.descriptor) else { return }
      defer { close(connection) }
      if let request = try? UnixSocket.receive(ControlRequest.self, from: connection), request.command == .status {
        try? UnixSocket.send(ControlReply(status: StatusReport(agentRunning: true, version: "0.1.0", pid: 7)), on: connection)
      }
    }
    server.start()

    // Act
    let client = try UnixSocket.connect(to: path)
    defer { close(client) }
    let peer = UnixSocket.peerPID(client)
    try UnixSocket.send(ControlRequest(command: .status), on: client)
    let reply = try UnixSocket.receive(ControlReply.self, from: client)
    let mode = try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int

    // Assert: the other end is this test process itself, and the kernel says so.
    #expect(reply.status?.pid == 7)
    #expect(mode == 0o600)
    #expect(peer == getpid())
  }

  @Test("A control socket lives below the user's own temporary folder")
  func aControlSocketLivesBelowTheUsersOwnTemporaryFolder() throws {
    // Arrange
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/ms-modern-\(UUID().uuidString.prefix(8))"))
    let root = try #require(PathLayout.userTemporaryDirectory)

    // Act
    let path = layout.agentSocketPath

    // Assert: a foreign account cannot claim the socket namespace first in shared /tmp.
    #expect(path.hasPrefix(root.path + "/multi-scale/"))
    #expect(!path.hasPrefix("/tmp/multi-scale-"))
    #expect(path.utf8.count <= PathLayout.maximumSocketPathLength)
  }

  @Test("The legacy endpoint of a short state folder stays beside it during an upgrade")
  func theLegacyEndpointOfAShortStateFolderStaysBesideItDuringAnUpgrade() {
    // Arrange
    let state = URL(fileURLWithPath: "/tmp/ms-legacy")
    let layout = PathLayout(stateDirectory: state)

    // Act
    let agent = layout.legacyAgentSocketPath
    let keeper = layout.legacyKeeperSocketPath

    // Assert
    #expect(agent == "/tmp/ms-legacy/agent.sock")
    #expect(keeper == "/tmp/ms-legacy/keeper.sock")
    #expect(layout.agentSocketPaths == [layout.agentSocketPath, agent])
    #expect(layout.keeperSocketPaths == [layout.keeperSocketPath, keeper])
  }

  @Test("Aliases of one state folder produce one control endpoint")
  func aliasesOfOneStateFolderProduceOneControlEndpoint() throws {
    // Arrange: one real folder, a link to it, and on a case-insensitive volume another casing of its name.
    let base = temporaryFolder()
    let real = base.appendingPathComponent("MsStateAlias")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    let link = base.appendingPathComponent("state-link")
    try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
    let cased = base.appendingPathComponent("msstatealias")

    // Act
    let identifiers = [real, link, cased].map { PathLayout(stateDirectory: $0).installationIdentifier }

    // Assert: every spelling that opens the same directory reaches the same agent.
    #expect(identifiers[1] == identifiers[0])
    #expect(identifiers[2] == identifiers[0])
  }

  @Test("Replacing the state folder with a link does not rename the installation a running agent answers to")
  func replacingTheStateFolderWithALinkDoesNotRenameTheInstallation() throws {
    // Arrange: a state folder whose identifier the agent resolved while it was real.
    let base = temporaryFolder()
    let real = base.appendingPathComponent("ms-rebind-state")
    let target = base.appendingPathComponent("ms-rebind-target")
    try FileManager.default.createDirectory(at: real, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: real)
    let before = layout.installationIdentifier

    // Act: the folder is replaced by a link to another private folder.
    try FileManager.default.removeItem(at: real)
    try FileManager.default.createSymbolicLink(at: real, withDestinationURL: target)

    // Assert: the identity this process committed to does not move with the rebind.
    #expect(layout.installationIdentifier == before)
  }

  @Test("Control endpoints use a collision-resistant state identity")
  func controlEndpointsUseACollisionResistantStateIdentity() {
    // Arrange
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/ms-one"))
    let other = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/ms-two"))

    // Act
    let token = layout.installationIdentifier
    let path = layout.agentSocketPath

    // Assert: 128 bits of a SHA-256 digest, in a file-name-safe alphabet.
    #expect(token.count == 22)
    #expect(token.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
    #expect(token != other.installationIdentifier)
    #expect(path.contains(token + "-agent.sock"))
  }

  @Test("A control request carries the installation identity only when it knows it")
  func aControlRequestCarriesTheInstallationIdentityOnlyWhenItKnowsIt() throws {
    // Arrange
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    let legacy = Data(#"{"command":"status"}"#.utf8)

    // Act
    let withoutIdentity = String(decoding: try encoder.encode(ControlRequest(command: .status)), as: UTF8.self)
    let decodedLegacy = try JSONDecoder().decode(ControlRequest.self, from: legacy)
    var modern = ControlRequest(command: .status)
    modern.installation = "abc"

    // Assert: an old peer can still decode the request, and a new one can prove its folder.
    #expect(withoutIdentity == #"{"command":"status"}"#)
    #expect(decodedLegacy.installation == nil)
    #expect(modern.installation == "abc")
  }

  @Test("The control server ignores a request for another state folder")
  func theControlServerIgnoresARequestForAnotherStateFolder() throws {
    // Arrange: a modern listener for one state folder.
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/ms-control-\(UUID().uuidString.prefix(8))"))
    let server = ControlServer(path: layout.agentSocketPath, installation: layout.installationIdentifier) { _ in
      ControlServer.Answer(reply: ControlReply(status: StatusReport(agentRunning: true)))
    }
    try server.start()
    defer { server.stop() }

    // Act: a wrong folder asks first, then the right one.
    let wrong = try UnixSocket.connect(to: layout.agentSocketPath, timeout: 1)
    defer { close(wrong) }
    var wrongRequest = ControlRequest(command: .status)
    wrongRequest.installation = PathLayout(stateDirectory: URL(fileURLWithPath: "/tmp/ms-other")).installationIdentifier
    try UnixSocket.send(wrongRequest, on: wrong)
    let wrongReply = try? UnixSocket.receive(ControlReply.self, from: wrong, within: 1)

    let right = try UnixSocket.connect(to: layout.agentSocketPath, timeout: 1)
    defer { close(right) }
    var rightRequest = ControlRequest(command: .status)
    rightRequest.installation = layout.installationIdentifier
    try UnixSocket.send(rightRequest, on: right)
    let rightReply = try UnixSocket.receive(ControlReply.self, from: right, within: 1)

    // Assert
    #expect(wrongReply == nil)
    #expect(rightReply.status?.agentRunning == true)
  }

  @Test("A hashed legacy agent endpoint is not trusted even when its peer holds the lock file")
  func aHashedLegacyAgentEndpointIsNotTrustedEvenWhenItsPeerHoldsTheLockFile() throws {
    // Arrange: a state path too long for the old in-folder socket endpoint.
    let root = temporaryFolder()
    let nested = root.appendingPathComponent(String(repeating: "very-long-state-folder-name-", count: 4)).appendingPathComponent("state")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: nested)
    try #require(layout.legacySocketUsesHashedFallback(named: "agent.sock"))
    let listener = try UnixSocket.listen(at: layout.legacyAgentSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyAgentSocketPath)
    }

    // Act: first the listener's process holds no agent lock; then it holds this one.
    let unverified = CommandLineClient.connectToAgent(layout: layout)
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))
    var verified: Int32?
    withExtendedLifetime(lock) {
      verified = CommandLineClient.connectToAgent(layout: layout)
    }

    // Assert: macOS cannot attribute a `flock` to the peer, so this fallback fails closed.
    #expect(unverified == nil)
    #expect(verified == nil)
    if let verified { close(verified) }
  }

  @Test("A hashed legacy agent endpoint that only holds the lock file open is not trusted")
  func aHashedLegacyAgentEndpointThatOnlyHoldsTheLockFileOpenIsNotTrusted() throws {
    // Arrange: a state path too long for the old in-folder socket endpoint, with a listener in this process.
    let root = temporaryFolder()
    let nested = root.appendingPathComponent(String(repeating: "very-long-state-folder-name-", count: 4)).appendingPathComponent("state")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: nested)
    try #require(layout.legacySocketUsesHashedFallback(named: "agent.sock"))
    let listener = try UnixSocket.listen(at: layout.legacyAgentSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyAgentSocketPath)
    }
    FileManager.default.createFile(atPath: layout.agentLockURL.path, contents: Data())
    let merelyOpen = open(layout.agentLockURL.path, O_RDWR | O_CLOEXEC)
    try #require(merelyOpen >= 0)
    defer { close(merelyOpen) }

    // Act
    let connection = CommandLineClient.connectToAgent(layout: layout)

    // Assert: the file being open is not ownership; nobody holds its exclusive lock here.
    #expect(connection == nil)
    if let connection { close(connection) }
  }

  @Test("A held agent lock at an unverifiable legacy endpoint is an upgrade diagnostic, not an offline agent")
  func aHeldAgentLockAtAnUnverifiableLegacyEndpointIsAnUpgradeDiagnostic() throws {
    // Arrange: a state path too long for the old endpoint, with the inner agent lock held.
    let root = temporaryFolder()
    let nested = root.appendingPathComponent(String(repeating: "very-long-state-folder-name-", count: 4)).appendingPathComponent("state")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: nested)
    try #require(layout.legacySocketUsesHashedFallback(named: "agent.sock"))
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))

    // Act / Assert: the lock holder cannot be reached safely, but it is not absent either.
    withExtendedLifetime(lock) {
      let reply = CommandLineClient.unreachableAgentAfterUpgrade(layout: layout)
      #expect(reply?.failure?.code == .agentUnreachableAfterUpgrade)
      #expect(reply?.failure?.what == Strings.Failures.agentUnreachableAfterUpgrade)
    }
  }

  @Test("A live agent whose short legacy socket is missing is unreachable, not offline")
  func aLiveAgentWhoseShortLegacySocketIsMissingIsUnreachable() throws {
    // Arrange: a short state path, so the previous endpoint would have been installation-specific.
    let state = URL(fileURLWithPath: "/tmp/ms-upgrade-missing-\(UUID().uuidString.prefix(8))")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: state) }
    let layout = PathLayout(stateDirectory: state)
    try #require(!layout.legacySocketUsesHashedFallback(named: "agent.sock"))
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))

    // Act: the endpoint is absent while the owner lives.
    let reply = withExtendedLifetime(lock) { CommandLineClient.unreachableAgentAfterUpgrade(layout: layout) }

    // Assert: the command line must not tell the user that nobody runs.
    #expect(reply?.failure?.code == .agentUnreachableAfterUpgrade)
    #expect(reply?.failure?.what == Strings.Failures.agentUnreachableAfterUpgrade)
  }

  @Test("A hashed legacy keeper endpoint is not trusted even when its peer holds the lock file")
  func aHashedLegacyKeeperEndpointIsNotTrustedEvenWhenItsPeerHoldsTheLockFile() throws {
    // Arrange: a state path too long for the old in-folder socket endpoint.
    let root = temporaryFolder()
    let nested = root.appendingPathComponent(String(repeating: "very-long-state-folder-name-", count: 4)).appendingPathComponent("state")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: nested)
    try #require(layout.legacySocketUsesHashedFallback(named: "keeper.sock"))
    let listener = try UnixSocket.listen(at: layout.legacyKeeperSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyKeeperSocketPath)
    }

    // Act: first the listener's process holds no keeper lock; then it holds this one.
    let unverified = KeeperClient.connectToKeeper(layout: layout)
    let lock = try #require(try FileLock.take(url: layout.keeperLockURL))
    var verified: Int32?
    withExtendedLifetime(lock) {
      verified = KeeperClient.connectToKeeper(layout: layout)
    }

    // Assert: macOS cannot attribute a `flock` to the peer, so this fallback fails closed.
    #expect(unverified == nil)
    #expect(verified == nil)
    if let verified { close(verified) }
  }

  @Test("A colliding legacy keeper endpoint does not count as this installation's keeper running")
  func aCollidingLegacyKeeperEndpointDoesNotCountAsRunning() throws {
    // Arrange: a state path too long for the old in-folder socket endpoint, with a foreign listener there.
    let root = temporaryFolder()
    let nested = root.appendingPathComponent(String(repeating: "very-long-state-folder-name-", count: 4)).appendingPathComponent("state")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: nested)
    try #require(layout.legacySocketUsesHashedFallback(named: "keeper.sock"))
    let listener = try UnixSocket.listen(at: layout.legacyKeeperSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyKeeperSocketPath)
    }

    // Act
    let running = KeeperClient.isRunning(layout: layout)

    // Assert: answering on a colliding endpoint is not proof that this installation's keeper runs.
    #expect(running == false)
  }

  @Test("A restore does not fall back offline while an unreachable upgraded agent holds the lock")
  func aRestoreDoesNotFallBackOfflineBesideAnUnreachableUpgradedAgent() throws {
    // Arrange: a state path too long for the old endpoint, with the inner agent lock held.
    let root = temporaryFolder()
    let nested = root.appendingPathComponent(String(repeating: "very-long-state-folder-name-", count: 4)).appendingPathComponent("state")
    try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: nested)
    try #require(layout.legacySocketUsesHashedFallback(named: "agent.sock"))
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))

    // Act: no endpoint can be reached, and the restore's offline path is the one that would answer.
    var offlineUsed = false
    let reply = withExtendedLifetime(lock) {
      CommandLineClient.offlineReplyWhenNoAgent(layout: layout) {
        offlineUsed = true
        return ControlReply()
      }
    }

    // Assert: a live owner that cannot be reached is never "no agent".
    #expect(offlineUsed == false)
    #expect(reply.failure?.code == .agentUnreachableAfterUpgrade)
  }

  @Test("A legacy agent endpoint that is a link is not trusted even when the agent lock is held")
  func aLinkedLegacyAgentEndpointIsNotTrustedEvenWhenTheAgentLockIsHeld() throws {
    // Arrange: a working listener elsewhere, with the legacy endpoint turned into a link to it.
    let root = URL(fileURLWithPath: "/tmp/ms-agent-link-\(UUID().uuidString.prefix(8))")
    let state = root.appendingPathComponent("s")
    let other = root.appendingPathComponent("o")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = PathLayout(stateDirectory: state)
    let otherSocket = other.appendingPathComponent("agent.sock").path
    let listener = try UnixSocket.listen(at: otherSocket)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(otherSocket)
    }
    try FileManager.default.createSymbolicLink(atPath: layout.legacyAgentSocketPath, withDestinationPath: otherSocket)
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))

    // Act
    let connection = withExtendedLifetime(lock) { CommandLineClient.connectToAgent(layout: layout) }

    // Assert: the lock says this installation is owned, but the link is not its endpoint.
    #expect(connection == nil)
    if let connection { close(connection) }
  }

  @Test("A legacy keeper endpoint that is a link is not trusted even when the keeper lock is held")
  func aLinkedLegacyKeeperEndpointIsNotTrustedEvenWhenTheKeeperLockIsHeld() throws {
    // Arrange: a working listener elsewhere, with the legacy endpoint turned into a link to it.
    let root = URL(fileURLWithPath: "/tmp/ms-keeper-link-\(UUID().uuidString.prefix(8))")
    let state = root.appendingPathComponent("s")
    let other = root.appendingPathComponent("o")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: root) }
    let layout = PathLayout(stateDirectory: state)
    let otherSocket = other.appendingPathComponent("keeper.sock").path
    let listener = try UnixSocket.listen(at: otherSocket)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(otherSocket)
    }
    try FileManager.default.createSymbolicLink(atPath: layout.legacyKeeperSocketPath, withDestinationPath: otherSocket)
    let lock = try #require(try FileLock.take(url: layout.keeperLockURL))

    // Act
    let connection = withExtendedLifetime(lock) { KeeperClient.connectToKeeper(layout: layout) }

    // Assert: the lock says this installation is owned, but the link is not its endpoint.
    #expect(connection == nil)
    if let connection { close(connection) }
  }

  @Test("A new command line reaches a surviving agent on its legacy endpoint")
  func aNewCommandLineReachesASurvivingAgentOnItsLegacyEndpoint() throws {
    // Arrange: only the endpoint of a previous-version agent listens.
    let suffix = UUID().uuidString.prefix(8)
    let state = URL(fileURLWithPath: "/tmp/ms-upgrade-agent-\(suffix)")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: state) }
    let layout = PathLayout(stateDirectory: state)
    let listener = try UnixSocket.listen(at: layout.legacyAgentSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyAgentSocketPath)
    }

    // Act: first nobody owns this installation's agent lock; then it is held, as a surviving agent holds it.
    let unowned = CommandLineClient.connectToAgent(layout: layout)
    let lock = try #require(try FileLock.take(url: layout.agentLockURL))
    let connection = withExtendedLifetime(lock) { CommandLineClient.connectToAgent(layout: layout) }

    // Assert: the endpoint is compatibility evidence only together with the installation's ownership lock.
    #expect(unowned == nil)
    #expect(connection != nil)
    if let unowned { close(unowned) }
    if let connection { close(connection) }
  }

  @Test("A new agent reaches a surviving keeper on its legacy endpoint")
  func aNewAgentReachesASurvivingKeeperOnItsLegacyEndpoint() throws {
    // Arrange: only the endpoint of a previous-version keeper listens.
    let suffix = UUID().uuidString.prefix(8)
    let state = URL(fileURLWithPath: "/tmp/ms-upgrade-keeper-\(suffix)")
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: state) }
    let layout = PathLayout(stateDirectory: state)
    let listener = try UnixSocket.listen(at: layout.legacyKeeperSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.legacyKeeperSocketPath)
    }

    // Act: first nobody owns this installation's keeper lock; then it is held, as a surviving keeper holds it.
    let unowned = KeeperClient.connectToKeeper(layout: layout)
    let lock = try #require(try FileLock.take(url: layout.keeperLockURL))
    let connection = withExtendedLifetime(lock) { KeeperClient.connectToKeeper(layout: layout) }

    // Assert: the endpoint is compatibility evidence only together with the installation's ownership lock.
    #expect(unowned == nil)
    #expect(connection != nil)
    if let unowned { close(unowned) }
    if let connection { close(connection) }
  }

  @Test("Restore result cleanup refuses a directory replacement")
  func restoreResultCleanupRefusesADirectoryReplacement() throws {
    // Arrange: the result path is occupied by a directory with content the command never made.
    let root = temporaryFolder()
    let result = root.appendingPathComponent("restore-result-test.json")
    try FileManager.default.createDirectory(at: result, withIntermediateDirectories: true)
    let sentinel = result.appendingPathComponent("sentinel")
    try Data("keep".utf8).write(to: sentinel)

    // Act
    CommandLineClient.removeFileIfPresent(at: result)

    // Assert: cleanup is file-only; a directory replacement is never recursively deleted.
    #expect(FileManager.default.fileExists(atPath: sentinel.path))
    var isDirectory = ObjCBool(false)
    #expect(FileManager.default.fileExists(atPath: result.path, isDirectory: &isDirectory))
    #expect(isDirectory.boolValue)
  }

  @Test("The keeper accepts only a hello for its own state folder")
  func theKeeperAcceptsOnlyAHelloForItsOwnStateFolder() {
    // Arrange
    let expected = "abc"

    // Act
    let missing = KeeperPolicy.installationProblem(received: nil, expected: expected)
    let wrong = KeeperPolicy.installationProblem(received: "def", expected: expected)
    let right = KeeperPolicy.installationProblem(received: "abc", expected: expected)

    // Assert
    #expect(missing == "this keeper belongs to another state folder")
    #expect(wrong == "this keeper belongs to another state folder")
    #expect(right == nil)
  }

  @Test("A keeper hello carries installation identity without breaking old peers")
  func aKeeperHelloCarriesInstallationIdentityWithoutBreakingOldPeers() throws {
    // Arrange
    let legacy = Data(#"{"hello":{"pid":4242,"role":"agent"}}"#.utf8)

    // Act
    let decodedLegacy = try JSONDecoder().decode(KeeperRequest.self, from: legacy)
    let modern = KeeperRequest.hello(role: .agent, pid: 4242, installation: "abc")
    let line = try JSONEncoder().encode(modern)
    let decodedModern = try JSONDecoder().decode(KeeperRequest.self, from: line)

    // Assert
    #expect(decodedLegacy == .hello(role: .agent, pid: 4242))
    #expect(decodedModern == modern)
  }

  @Test("A running listener keeps another listener from taking its socket")
  func aRunningListenerKeepsAnotherListenerFromTakingItsSocket() throws {
    // Arrange: one listener owns the socket path.
    let folder = "/tmp/ms-test-\(UUID().uuidString.prefix(8))"
    defer { try? FileManager.default.removeItem(atPath: folder) }
    let path = folder + "/agent.sock"
    let listener = try UnixSocket.listen(at: path)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
    }
    var before = stat()
    try #require(stat(path, &before) == 0)
    var second: SocketListener?

    // Act: a second owner tries to bind the same public control path.
    #expect(throws: (any Error).self) {
      second = try UnixSocket.listen(at: path)
    }
    if let second {
      close(second.descriptor)
      withExtendedLifetime(second.ownership) {}
    }
    var after = stat()
    try #require(stat(path, &after) == 0)

    // Assert: the incumbent's socket file was neither unlinked nor replaced.
    #expect(after.st_ino == before.st_ino)
  }

  @Test("The control socket stays reachable when the state folder is replaced")
  func theControlSocketStaysReachableWhenTheStateFolderIsReplaced() throws {
    // Arrange: an agent owns a socket for a short state path.
    let suffix = UUID().uuidString.prefix(8)
    let state = URL(fileURLWithPath: "/tmp/ms8-\(suffix)")
    let aside = URL(fileURLWithPath: "/tmp/ms8a-\(suffix)")
    defer {
      try? FileManager.default.removeItem(at: state)
      try? FileManager.default.removeItem(at: aside)
    }
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)
    let layout = PathLayout(stateDirectory: state)
    let listener = try UnixSocket.listen(at: layout.agentSocketPath)
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
      unlink(layout.agentSocketPath)
    }

    // Act: the state directory is renamed away and a replacement takes the public path.
    try FileManager.default.moveItem(at: state, to: aside)
    try FileManager.default.createDirectory(at: state, withIntermediateDirectories: true)

    // Assert: the command line still reaches the running agent through the public state path's socket.
    let connection = try UnixSocket.connect(to: layout.agentSocketPath, timeout: 1)
    close(connection)
  }

  @Test("A legacy socket path that is too long for a socket address falls back to a short folder under /tmp")
  func aLongLegacySocketPathFallsBack() {
    // Arrange
    let deep = URL(fileURLWithPath: "/Users/someone-with-a-very-long-account-name/Library/Application Support/multi-scale-with-a-long-suffix-for-testing")
    let layout = PathLayout(stateDirectory: deep)

    let other = PathLayout(
      stateDirectory: URL(
        fileURLWithPath: "/Users/someone-with-a-very-long-account-name/Library/Application Support/multi-scale-with-another-suffix-for-testing"))

    // Act
    let path = layout.legacySocketPath(named: "agent.sock")
    let otherPath = other.legacySocketPath(named: "agent.sock")

    // Assert: each state folder gets a socket of its own.
    #expect(path == "/tmp/multi-scale-\(getuid())/ad2c7536-agent.sock")
    #expect(otherPath == "/tmp/multi-scale-\(getuid())/eccf4791-agent.sock")
  }

  @Test("A state folder and a link to it lead to the same control socket, so the command line finds the agent")
  func aLinkToTheStateFolderSharesItsSocket() throws {
    // Arrange: a folder whose path is too long for a socket address, and a short link to it.
    let long = temporaryFolder().appendingPathComponent(String(repeating: "state-folder-with-a-long-name-", count: 3))
    try FileManager.default.createDirectory(at: long, withIntermediateDirectories: true)
    let link = "/tmp/ms-link-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createSymbolicLink(atPath: link, withDestinationPath: long.path)
    defer { try? FileManager.default.removeItem(atPath: link) }

    // Act: the agent was started with the folder, the command line with the link.
    let agent = PathLayout.forOverride(long.path).agentSocketPath
    let commandLine = PathLayout.forOverride(link).agentSocketPath

    // Assert
    let root = try #require(PathLayout.userTemporaryDirectory)
    #expect(commandLine == agent)
    #expect(agent.hasPrefix(root.path + "/multi-scale/"))
  }

  @Test("A state folder that is named relative to the working directory or through `..` is one absolute folder")
  func aStateFolderHasOneName() {
    // Arrange: `MULTI_SCALE_HOME=state` typed in /Users/bob/work, and a path with `..` and `.` in it.
    let typed = "state"
    let withDots = "/Users/bob/work/../other/./state"

    // Act
    let relative = PathLayout.forOverride(typed, workingDirectory: "/Users/bob/work").stateDirectory.path
    let throughDots = PathLayout.forOverride(withDots).stateDirectory.path

    // Assert
    #expect(relative == "/Users/bob/work/state")
    #expect(throughDots == "/Users/bob/other/state")
  }

  @Test("A path that starts in the home folder and leaves it through `..` is shown by its last part only")
  func aPathThatLeavesTheHomeFolderIsNotShown() {
    // Arrange
    let leaving = "/Users/bob/../../Volumes/Work/Client Name/recovery"

    // Act
    let shown = Redaction.pathForReport(leaving, home: "/Users/bob")

    // Assert
    #expect(shown == "recovery (in a folder outside the home folder)")
  }

  @Test("A socket is not opened in a folder that belongs to another user")
  func aSocketIsNotOpenedInAForeignFolder() {
    // Arrange: the system's temporary folder belongs to root.
    let path = "/private/tmp/ms-test-\(UUID().uuidString.prefix(8)).sock"

    // Act / Assert
    #expect(throws: SocketError.foreignFolder("/private/tmp")) { try UnixSocket.listen(at: path) }
    #expect(!FileManager.default.fileExists(atPath: path))
  }

  @Test("A lock whose file cannot be created is reported as unusable, not as held by somebody else")
  func anUnusableLockIsNotTakenForAHeldOne() {
    // Arrange: nothing can be created below a regular file.
    let file = temporaryFolder().appendingPathComponent("not-a-folder")
    FileManager.default.createFile(atPath: file.path, contents: Data())
    let url = file.appendingPathComponent("agent.lock")

    // Act / Assert
    #expect(throws: FileLockError.unavailable(path: url.path, reason: "Not a directory")) { try FileLock.take(url: url) }
  }

  @Test("A log that reached its size limit is set aside and a new one is begun, so the logs cannot grow without bound")
  func aFullLogIsSetAside() throws {
    // Arrange
    let url = temporaryFolder().appendingPathComponent("agent.log")

    // Act: 11 bytes, then 23, which is over the limit of 16 at the third line.
    LogFile.append("first line\n", to: url, sizeLimit: 16)
    LogFile.append("second line\n", to: url, sizeLimit: 16)
    LogFile.append("third line\n", to: url, sizeLimit: 16)

    // Assert
    #expect(try String(contentsOf: url, encoding: .utf8) == "third line\n")
    #expect(try String(contentsOf: URL(fileURLWithPath: url.path + ".1"), encoding: .utf8) == "first line\nsecond line\n")
  }

  @Test("Settings that cannot be read are kept beside the new file instead of being overwritten by the defaults")
  func unreadableSettingsAreKept() throws {
    // Arrange: a hand edit gone wrong.
    let url = temporaryFolder().appendingPathComponent("settings.json")
    try Data("{ \"showHUD\": \"yes\" ".utf8).write(to: url)
    let store = FileSettingsStore(url: url)

    // Act
    let loaded = store.load()
    try store.save(loaded)

    // Assert
    #expect(loaded == Settings())
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == "{ \"showHUD\": \"yes\" ")
    #expect(store.unreadableURL.lastPathComponent == "settings.unreadable.json")
    #expect(store.load() == Settings())
  }

  @Test("A macOS without the private display classes is named as the problem, with the classes that are missing")
  func missingPrivateClassesAreNamed() {
    // Arrange
    let present: Set = ["CGVirtualDisplay", "CGVirtualDisplayMode"]

    // Act
    let missing = PrivateDisplayAPI.missingClasses { present.contains($0) }

    // Assert
    #expect(missing == ["CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings"])
    #expect(
      PrivateDisplayAPI.problem(missing: missing)
        == "this macOS has no virtual display API (missing: CGVirtualDisplayDescriptor, CGVirtualDisplaySettings)")
  }

  @Test("A sender that hands over its request a byte at a time is cut off after the time for the whole request")
  func aTricklingSenderIsCutOff() throws {
    // Arrange: a byte every 50 ms, and never the line break that ends a request.
    var pair: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    let reader = pair[0]
    let sender = pair[1]
    // The reader closes while the sender still writes. Without this the
    // signal for that write would end the whole test run, not this test.
    var noSignal: Int32 = 1
    #expect(setsockopt(sender, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, socklen_t(MemoryLayout<Int32>.size)) == 0)
    defer { close(reader) }
    let trickle = Thread {
      var byte = UInt8(ascii: "x")
      for _ in 0..<40 {
        if write(sender, &byte, 1) != 1 { break }
        usleep(50_000)
      }
      close(sender)
    }
    trickle.start()
    let started = ProcessInfo.processInfo.systemUptime

    // Act / Assert: without the limit the read would end only when the sender closes, after two seconds.
    #expect(throws: SocketError.timedOut) { try UnixSocket.readLine(from: reader, within: 0.3) }
    #expect(ProcessInfo.processInfo.systemUptime - started < 1)
  }

  @Test("A full log that another process is setting aside right now is not set aside a second time")
  func aLogIsSetAsideByOneProcessOnly() throws {
    // Arrange: the log is over its limit of 16 bytes, and "another process" holds the lock of the one that sets it aside.
    let url = temporaryFolder().appendingPathComponent("agent.log")
    LogFile.append("first line, long enough\n", to: url, sizeLimit: 16)
    // Close-on-exec: tests run side by side, and a program that another test
    // starts at this moment would inherit the descriptor and keep the lock.
    let other = open(url.path, O_RDONLY | O_CLOEXEC)
    try #require(other >= 0)
    try #require(flock(other, LOCK_EX | LOCK_NB) == 0)

    // Act: this writer finds the log full too.
    LogFile.append("second line\n", to: url, sizeLimit: 16)
    let asideWhileLocked = FileManager.default.fileExists(atPath: url.path + ".1")
    close(other)
    // Tests run side by side, and one of them starts a program. A program
    // that is started in this very moment holds a copy of every descriptor
    // for an instant, the lock with it: wait until the lock is really free.
    let probe = open(url.path, O_RDONLY | O_CLOEXEC)
    try #require(probe >= 0)
    // For two seconds at most: a lock that never comes free fails the test instead of holding it for ever.
    var free = false
    for _ in 0..<2000 where !free {
      free = flock(probe, LOCK_EX | LOCK_NB) == 0
      if !free { usleep(1_000) }
    }
    // Given back by name: the probe took the lock to see that it is free. A
    // close alone leaves it taken for as long as a program that another
    // test starts in this moment holds its copy of the descriptor, and the
    // third line below would then find the log locked and not set it aside.
    flock(probe, LOCK_UN)
    close(probe)
    try #require(free)
    LogFile.append("third line\n", to: url, sizeLimit: 16)

    // Assert: a second rename would have put a nearly empty log over the full one.
    #expect(asideWhileLocked == false)
    #expect(try String(contentsOf: URL(fileURLWithPath: url.path + ".1"), encoding: .utf8) == "first line, long enough\nsecond line\n")
    #expect(try String(contentsOf: url, encoding: .utf8) == "third line\n")
  }

  @Test("The journal keeps where a window's display was, and a journal from before that was recorded still loads")
  func theDisplaysBoundsTravelWithTheEntry() throws {
    // Arrange
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main",
      realFrame: CGRect(x: 2000, y: 100, width: 900, height: 632), realDisplayID: 2, realDisplayUUID: "DISPLAY-2",
      relativeFrame: CGRect(x: 272, y: 75, width: 900, height: 632), stateSince: Date(timeIntervalSince1970: 0),
      realDisplayBounds: CGRect(x: 1728, y: 0, width: 1920, height: 1080))
    let older = #"{"entries":[{"pid":100,"windowNumber":11,"title":"Main","realFrame":[[220,225],[900,632]]}]}"#

    // Act
    let copy = try JSONDecoder().decode(JournalEntry.self, from: try JSONEncoder().encode(entry))
    let fromOlder = try JSONDecoder().decode(Journal.self, from: Data(older.utf8))

    // Assert
    #expect(copy.realDisplayBounds == CGRect(x: 1728, y: 0, width: 1920, height: 1080))
    #expect(fromOlder.entries.map(\.realDisplayBounds) == [nil])
    #expect(fromOlder.entries.map(\.realFrame) == [CGRect(x: 220, y: 225, width: 900, height: 632)])
  }

  @Test("The uncertainty of an unanswered move survives a save and a load")
  func theUncertaintyOfAnUnansweredMoveTravelsWithTheEntry() throws {
    // Arrange
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main",
      realFrame: CGRect(x: 2000, y: 100, width: 900, height: 632), realDisplayID: 2, realDisplayUUID: "DISPLAY-2",
      relativeFrame: CGRect(x: 272, y: 75, width: 900, height: 632), zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
      zoomedFrameUncertaintyLimit: CGSize(width: 900, height: 632), stateSince: Date(timeIntervalSince1970: 0))

    // Act
    let copy = try JSONDecoder().decode(JournalEntry.self, from: try JSONEncoder().encode(entry))

    // Assert
    #expect(copy.zoomedFrameUncertaintyLimit == CGSize(width: 900, height: 632))
  }

  @Test("A journal file of zero bytes is damage, not \"nothing is away\"")
  func anEmptyJournalFileIsDamage() throws {
    // Arrange: the writer never leaves an empty file, so something else emptied this one.
    let url = temporaryFolder().appendingPathComponent("journal.json")
    FileManager.default.createFile(atPath: url.path, contents: Data())
    let store = FileJournalStore(url: url)

    // Act / Assert: "nothing is away" would let the displays go with windows on them.
    #expect(throws: JournalError.unreadable(path: url.path)) { try store.load() }
  }

  @Test("Settings written by a newer version are kept beside the file before this version writes its own")
  func settingsOfANewerVersionAreKept() throws {
    // Arrange: a newer version added a preference this one does not know.
    let url = temporaryFolder().appendingPathComponent("settings.json")
    let newer = #"{"schema":2,"showHUD":false,"somethingNew":"kept"}"#
    try Data(newer.utf8).write(to: url)
    let store = FileSettingsStore(url: url)
    var settings = store.load()

    // Act: this version changes a preference and saves.
    settings.showSelfZoomHint = false
    try store.save(settings)
    // And once more: the file is this version's own by now, and the copy must not be replaced by it.
    settings.pointerSpeedCompensation = false
    try store.save(settings)

    // Assert: what the newer version wrote is still there, word for word.
    #expect(settings.showHUD == false)
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == newer)
    #expect(store.load().showSelfZoomHint == false)
    #expect(store.load().pointerSpeedCompensation == false)
  }

  @Test("Settings that could not be read when the tool started are kept beside the file when they can be read at the first save")
  func settingsThatWereNotReadAreNotWrittenOver() throws {
    // Arrange: the file cannot be read at the start, so the tool runs with the defaults. Then it can be read again.
    let url = temporaryFolder().appendingPathComponent("settings.json")
    try Data("{ \"showHUD\": ".utf8).write(to: url)
    let store = FileSettingsStore(url: url)
    var settings = store.load()
    let theUsersSettings = #"{"schema":1,"showHUD":false,"apps":{"sh.brew.app":{"name":"Homebrew","step":150}}}"#
    try Data(theUsersSettings.utf8).write(to: url)

    // Act: one preference is changed, and the defaults plus that change are saved.
    settings.showSelfZoomHint = false
    try store.save(settings)

    // Assert: the user's file was not lost under the defaults.
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == theUsersSettings)
    #expect(store.load().apps.isEmpty)
  }

  @Test("Settings that cannot be read are not written over when no copy of them can be kept")
  func unreadableSettingsAreNotLostWithoutACopy() throws {
    // Arrange: a hand edit gone wrong, and the place for its copy is taken by a file that cannot be removed.
    let url = temporaryFolder().appendingPathComponent("settings.json")
    try Data("{ \"showHUD\": \"yes\" ".utf8).write(to: url)
    let store = FileSettingsStore(url: url)
    try Data("an older copy".utf8).write(to: store.unreadableURL)
    #expect(chflags(store.unreadableURL.path, UInt32(UF_IMMUTABLE)) == 0)
    defer { chflags(store.unreadableURL.path, 0) }

    // Act
    let saved = Result { try store.save(Settings()) }

    // Assert: the save fails, and the file still holds what the user wrote.
    #expect(throws: (any Error).self) { try saved.get() }
    #expect(try String(contentsOf: url, encoding: .utf8) == "{ \"showHUD\": \"yes\" ")
  }

  @Test("Each `multi-scale restore` has a result file of its own, and a restore nobody asked for has the shared one")
  func theRestoreResultIsTheAskersOwn() {
    // Arrange
    let layout = PathLayout(stateDirectory: URL(fileURLWithPath: "/state", isDirectory: true))

    // Act
    let askers = [RestoreAsker("4711"), RestoreAsker("4712"), nil]
    let names = askers.map { layout.restoreResultURL(askedBy: $0).lastPathComponent }

    // Assert
    #expect(names == ["restore-result-4711.json", "restore-result-4712.json", "restore-result.json"])
  }

  @Test("A report shows a path inside the home folder with a tilde, and of a folder outside it only the last part")
  func aReportDoesNotShowAPathOutsideTheHomeFolder() {
    // Arrange
    let inside = "/Users/bob/Library/Logs/multi-scale/agent.log"
    let outside = "/Volumes/Work/Client Name/recovery"

    // Act
    let shown = [inside, outside].map { Redaction.pathForReport($0, home: "/Users/bob") }

    // Assert
    #expect(shown == ["~/Library/Logs/multi-scale/agent.log", "recovery (in a folder outside the home folder)"])
  }

  @Test("A folder whose name only begins like the home folder is not shown as if it were inside it")
  func aFolderBesideTheHomeFolderIsNotShortened() {
    // Arrange: the home folder is /Users/bob; the state folder is in /Users/bob+Client.
    let beside = "/Users/bob+Client/Project/state"

    // Act
    let inAReport = Redaction.pathForReport(beside, home: "/Users/bob")
    let inASentence = Redaction.shorten("the folder \(beside) cannot be written to", home: "/Users/bob")
    let homeItself = Redaction.shorten("the folder \"/Users/bob\" cannot be written to", home: "/Users/bob")

    // Assert: the last part only in a report, and untouched in a sentence. The home folder itself is still shortened.
    #expect(inAReport == "state (in a folder outside the home folder)")
    #expect(inASentence == "the folder /Users/bob+Client/Project/state cannot be written to")
    #expect(homeItself == "the folder \"~\" cannot be written to")
  }

  @Test("A journal in a folder that may not be entered is not taken for no journal")
  func aJournalThatCannotBeReachedIsNotMissing() throws {
    // Arrange: a journal with one entry, in a folder without any permission; and a folder with no journal at all.
    let locked = temporaryFolder().appendingPathComponent("locked")
    try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: true)
    try Data("{\"entries\":[],\"levels\":[]}".utf8).write(to: locked.appendingPathComponent("journal.json"))
    #expect(chmod(locked.path, 0o000) == 0)
    defer { chmod(locked.path, 0o700) }
    let empty = temporaryFolder()

    // Act
    let unreachable = Result { try FileJournalStore(url: locked.appendingPathComponent("journal.json")).load() }
    let missing = try FileJournalStore(url: empty.appendingPathComponent("journal.json")).load()

    // Assert
    #expect(throws: JournalError.unreadable(path: locked.appendingPathComponent("journal.json").path)) { try unreachable.get() }
    #expect(missing.entries.isEmpty)
  }

  // Value: protects=settings in a folder that the start could not reach are not lost at the first change once the folder is back: they stay, or are kept beside;
  // fails_when=a settings file whose folder was gone at the load counts as "no file", and the next save writes the defaults over it;
  // why_new=the kept-settings tests have a file that is there and cannot be read; none has its folder gone at the load; seam=none;
  // no_claim=a real volume (a folder that is moved away and back stands in), and the engine, whose fake settings store has no folder
  @Test("Settings whose folder was gone with its volume when the tool started are not lost at the first change once the folder is back")
  func settingsWhoseFolderWasGoneAtTheStartAreNotLost() throws {
    // Arrange: 150% is remembered for Homebrew. The state folder is gone when the tool loads its settings, and then it is back.
    let volume = temporaryFolder()
    let folder = volume.appendingPathComponent("state")
    let elsewhere = volume.appendingPathComponent("elsewhere")
    let url = folder.appendingPathComponent("settings.json")
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(#"{"schema":1,"apps":{"sh.brew.app":{"name":"Homebrew","step":150}}}"#.utf8).write(to: url)
    try FileManager.default.moveItem(at: folder, to: elsewhere)
    let store = FileSettingsStore(url: url)
    var settings = store.load()
    try FileManager.default.moveItem(at: elsewhere, to: folder)

    // Act: the user zooms Notes.
    settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    try store.save(settings)

    // Assert: what was remembered for Homebrew is in the file, or in the file that is kept beside it.
    let inTheFile = store.load().step(for: "sh.brew.app")
    let keptBeside = FileSettingsStore(url: store.unreadableURL).load().step(for: "sh.brew.app")
    #expect([inTheFile, keptBeside].contains(150))
  }

  @Test("Settings that cannot be read at all are kept beside the new file, not written over")
  func settingsWithoutTheRightToReadAreKept() throws {
    // Arrange: a settings file that this user may not read.
    let url = temporaryFolder().appendingPathComponent("settings.json")
    try Data("{\"showHUD\":false}".utf8).write(to: url)
    #expect(chmod(url.path, 0o000) == 0)
    let store = FileSettingsStore(url: url)

    // Act
    try store.save(store.load())
    chmod(store.unreadableURL.path, 0o600)

    // Assert: the old file is still there, under the other name, with what it held.
    #expect(try String(contentsOf: store.unreadableURL, encoding: .utf8) == "{\"showHUD\":false}")
    #expect(FileManager.default.fileExists(atPath: url.path))
  }

  @Test("The largest message can be sent as well as received, and one byte more is refused both ways")
  func oneLimitForBothDirections() throws {
    // Arrange: a message of exactly 64 KB, and one that is a byte longer.
    var pair: [Int32] = [0, 0]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    let reader = pair[0]
    let sender = pair[1]
    defer {
      close(reader)
      close(sender)
    }
    let largest = Data(repeating: UInt8(ascii: "a"), count: 65_536)
    let tooLong = Data(repeating: UInt8(ascii: "a"), count: 65_537)
    // The socket holds less than the message: somebody has to read while it is written.
    // Read by the thread, and looked at here only once that thread has ended.
    final class Received: @unchecked Sendable { var line: Data? }
    let received = Received()
    let reading = Thread { received.line = try? UnixSocket.readLine(from: reader, within: 5) }
    reading.start()

    // Act
    let sent = Result { try UnixSocket.writeLine(largest, to: sender) }
    while !reading.isFinished { usleep(1_000) }

    // Assert
    #expect(throws: Never.self) { try sent.get() }
    #expect(received.line?.count == 65_536)
    #expect(throws: SocketError.messageTooLong) { try UnixSocket.writeLine(tooLong, to: sender) }
  }

  @Test("A socket folder of this user's that others may write to is closed to them before a socket is made in it")
  func aSocketFolderIsThisUsersAlone() throws {
    // Arrange: a folder under /tmp that everybody may write to.
    let folder = "/tmp/ms-test-\(UUID().uuidString.prefix(8))"
    try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
    try #require(chmod(folder, 0o777) == 0)
    defer { try? FileManager.default.removeItem(atPath: folder) }

    // Act
    let listener = try UnixSocket.listen(at: folder + "/agent.sock")
    defer {
      close(listener.descriptor)
      withExtendedLifetime(listener.ownership) {}
    }
    var after = stat()
    try #require(stat(folder, &after) == 0)

    // Assert
    #expect(after.st_mode & 0o777 == 0o700)
    #expect(SocketFolderRule.isOpenToOthers(mode: 0o40755) == false)
    #expect(SocketFolderRule.isOpenToOthers(mode: 0o40775) == true)
    #expect(SocketFolderRule.isOpenToOthers(mode: 0o40702) == true)
  }

  @Test("A silent sender is cut off by the connection's own limit when that is shorter than the time a whole line may take")
  func theShorterLimitHolds() throws {
    // Arrange: the connection allows 200 ms for a read, and the line may take five seconds in all. Nobody sends.
    var pair: [Int32] = [0, 0]
    try #require(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    let reader = pair[0]
    let sender = pair[1]
    defer {
      close(reader)
      close(sender)
    }
    UnixSocket.setTimeout(0.2, on: reader)
    let started = ProcessInfo.processInfo.systemUptime

    // Act / Assert: the read ends after the 200 ms, not after the five seconds.
    #expect(throws: SocketError.timedOut) { try UnixSocket.readLine(from: reader, within: 5) }
    #expect(ProcessInfo.processInfo.systemUptime - started < 2)
  }

  @Test("A sender that goes silent after one byte is cut off when the time for the request is over, not when the connection's own timeout is")
  func aSenderThatGoesSilentIsCutOff() throws {
    // Arrange: one byte after 150 ms, then nothing. The connection itself would wait five seconds for each read.
    var pair: [Int32] = [0, 0]
    #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
    let reader = pair[0]
    let sender = pair[1]
    defer {
      close(reader)
      close(sender)
    }
    UnixSocket.setTimeout(5, on: reader)
    let silent = Thread {
      usleep(150_000)
      var byte = UInt8(ascii: "x")
      _ = write(sender, &byte, 1)
    }
    silent.start()
    let started = ProcessInfo.processInfo.systemUptime

    // Act / Assert
    #expect(throws: SocketError.timedOut) { try UnixSocket.readLine(from: reader, within: 0.4) }
    #expect(ProcessInfo.processInfo.systemUptime - started < 1.5)
  }

  @Test("A link that another account made is no folder for the tool's sockets, also when it leads into this user's own folder")
  func aForeignLinkIsNoSocketFolder() {
    // Act: this user is 501. A link made by 502 into a folder of 501's; a link 501 made; a folder of 502's; a file.
    let foreignLink = SocketFolderRule.accepts(entryOwner: 502, targetOwner: 501, targetIsDirectory: true, user: 501)
    let ownLink = SocketFolderRule.accepts(entryOwner: 501, targetOwner: 501, targetIsDirectory: true, user: 501)
    let foreignFolder = SocketFolderRule.accepts(entryOwner: 502, targetOwner: 502, targetIsDirectory: true, user: 501)
    let aFile = SocketFolderRule.accepts(entryOwner: 501, targetOwner: 501, targetIsDirectory: false, user: 501)

    // Assert
    #expect([foreignLink, ownLink, foreignFolder, aFile] == [false, true, false, false])
  }

  @Test("Something that took four seconds to fail is left alone for the whole pause after that, and its row of failures is told once")
  func aFailedTryIsLeftAloneForTheWholePause() {
    // Arrange: a try that takes four seconds and fails, with a pause of five; and the time that passes.
    var pause = PauseAfterFailure(5)
    var uptime: TimeInterval = 100
    var tries = 0
    let failing = { () -> Bool in
      tries += 1
      uptime += 4
      return false
    }

    // Act: a try, one 4.9 seconds after it ended, one 5 seconds after it ended, and one 5 seconds after that which succeeds.
    let first = pause.attempt(now: { uptime }, failing)
    uptime += 4.9
    let tooSoon = pause.attempt(now: { uptime }, failing)
    uptime += 0.1
    let second = pause.attempt(now: { uptime }, failing)
    uptime += 5
    let third = pause.attempt(now: { uptime }, { true })
    let afterASuccess = pause.attempt(now: { uptime }, failing)

    // Assert: counted from the try's beginning, the pause would have left 0.9 seconds of itself.
    #expect(first == .failed(isFirst: true))
    #expect(tooSoon == .tooSoon)
    #expect(second == .failed(isFirst: false))
    #expect(third == .succeeded)
    #expect(afterASuccess == .failed(isFirst: true))
    #expect(tries == 3)
  }

  @Test("A window that is dragged for longer than the engine needs gets one look at a time, and one more for its last frame")
  func aDragDoesNotPileUpLooks() {
    // Arrange
    var looks = PendingLooks<Int32>()

    // Act: three changes during the wait, three more while the engine is at the look, then the engine is done twice.
    let duringTheWait = [looks.changed(7), looks.changed(7), looks.changed(7)]
    let first = looks.started(7)
    let whileTheEngineWorks = [looks.changed(7), looks.changed(7), looks.changed(7)]
    let afterTheFirstLook = looks.finished(7, look: first)
    let second = looks.started(7)
    let afterTheSecondLook = looks.finished(7, look: second)
    let afterEverything = looks.changed(7)

    // Assert: one wait is started for the first change, one more after the first look, and none after the second.
    #expect(duringTheWait == [true, false, false])
    #expect(whileTheEngineWorks == [false, false, false])
    #expect(afterTheFirstLook == true)
    #expect(afterTheSecondLook == false)
    #expect(afterEverything == true)
  }

  @Test("A look that ends after its app was forgotten does not start a second look beside the next one")
  func aLateLookLeavesTheNextOneAlone() {
    // Arrange: a look at app 7 is with the engine when the app is forgotten, and the app is watched again at once.
    var looks = PendingLooks<Int32>()
    _ = looks.changed(7)
    let old = looks.started(7)
    looks.forget(7)
    let watchedAgain = looks.changed(7)

    // Act: the old look ends while the new wait runs, and the window changes once more.
    let afterTheOldLook = looks.finished(7, look: old)
    let oneMoreChange = looks.changed(7)

    // Assert: the wait that runs sees that change. No second one is started.
    #expect(watchedAgain == true)
    #expect(afterTheOldLook == false)
    #expect(oneMoreChange == false)
  }

  @Test("A look that ends after its app was forgotten does not end the look that runs for the app now")
  func aLateLookDoesNotEndTheNextOne() {
    // Arrange: a look at app 7 is with the engine when the app is forgotten. The app is watched again, and its new
    // look is with the engine too before the old one ends.
    var looks = PendingLooks<Int32>()
    _ = looks.changed(7)
    let old = looks.started(7)
    looks.forget(7)
    _ = looks.changed(7)
    let new = looks.started(7)

    // Act: the old look ends, the window changes while the new look runs, and then the new look ends.
    let afterTheOldLook = looks.finished(7, look: old)
    let changeWhileTheNewRuns = looks.changed(7)
    let afterTheNewLook = looks.finished(7, look: new)

    // Assert: the change is kept for one more look after the one that runs. No second look starts beside it.
    #expect(afterTheOldLook == false)
    #expect(changeWhileTheNewRuns == false)
    #expect(afterTheNewLook == true)
  }

  @Test("An app that is no longer watched gets no further look, and two apps do not hold each other up")
  func looksOfOneAppDoNotConcernAnother() {
    // Arrange: a look at app 7 is with the engine, and its window changed again.
    var looks = PendingLooks<Int32>()
    _ = looks.changed(7)
    let look = looks.started(7)
    _ = looks.changed(7)

    // Act: app 8 changes, and app 7 is no longer watched before its look ends.
    let otherApp = looks.changed(8)
    looks.forget(7)
    let afterForgetting = looks.finished(7, look: look)

    // Assert
    #expect(otherApp == true)
    #expect(afterForgetting == false)
  }

  @Test("The agent answers a fixed number of requests at once: the next one is turned away, and a place is free again when a request ends")
  func requestPlacesAreLimited() {
    // Arrange
    let slots = RequestSlots(limit: 2)

    // Act
    let first = slots.enter()
    let second = slots.enter()
    let third = slots.enter()
    slots.leave()
    let afterOneEnded = slots.enter()

    // Assert
    #expect([first, second, third, afterOneEnded] == [true, true, false, true])
  }

  @Test("A journal write does not recreate a state folder that went away")
  func aJournalWriteDoesNotRecreateItsFolder() {
    // Arrange: a state folder that is not there, as after its volume went away.
    let parent = temporaryFolder()
    defer { try? FileManager.default.removeItem(at: parent) }
    let folder = parent.appendingPathComponent("gone")
    let store = FileJournalStore(url: folder.appendingPathComponent("journal.json"))

    // Act
    let result = Result {
      try store.save(
        Journal(entries: [
          JournalEntry(
            pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: CGRect(x: 100, y: 100, width: 900, height: 632),
            realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 100, y: 100, width: 900, height: 632),
            state: .active, stateSince: Date(timeIntervalSince1970: 0))
        ]))
    }

    // Assert: the write fails instead of putting the record into a replacement folder.
    #expect(throws: (any Error).self) { try result.get() }
    #expect(!FileManager.default.fileExists(atPath: folder.path))
  }

}
