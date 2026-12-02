import Foundation

/// One key press, reduced to what the shortcut rule needs.
///
/// The event tap builds this only for events that have Command held. An event
/// without Command leaves the tap before it is decoded, and nothing about any
/// key is ever stored (decision R8).
public struct KeyStroke: Equatable, Sendable {
  /// The character the keyboard produces under the current input source,
  /// for example "+" for Shift-; on a JIS keyboard.
  public let character: String
  public let command: Bool
  public let control: Bool
  public let option: Bool
  /// Whether the key is repeating because it is held down.
  public let isRepeat: Bool
  /// The number of the key on the keyboard, when the caller knows it. One
  /// key types several characters: "=" and, with Shift, "+".
  public let physicalKey: Int?

  public init(
    character: String, command: Bool, control: Bool = false, option: Bool = false, isRepeat: Bool = false, physicalKey: Int? = nil
  ) {
    self.character = character
    self.command = command
    self.control = control
    self.option = option
    self.isRepeat = isRepeat
    self.physicalKey = physicalKey
  }
}

/// The key equivalent of one menu item, as Accessibility reports it.
public struct MenuItemKey: Equatable, Sendable {
  public let character: String
  public let command: Bool
  public let control: Bool
  public let option: Bool
  /// Whether the item asks for Shift as well. Command-Shift-0 is another
  /// key than Command-0; Shift with "=" is how "+" is typed.
  public let shift: Bool

  public init(character: String, command: Bool = true, control: Bool = false, option: Bool = false, shift: Bool = false) {
    self.character = character
    self.command = command
    self.control = control
    self.option = option
    self.shift = shift
  }
}

/// What reading an app's menus found out about the zoom keys.
///
/// A reading has three possible results per key, because a failed or partial
/// read is not the same as "there is no such item" (decision R33).
public struct MenuReading: Equatable, Sendable {
  public enum Result: Equatable, Sendable {
    /// The app has a menu item on the key.
    case owns
    /// The whole menu bar was read and no item uses the key.
    case free
    /// The reading failed, timed out or stopped at a limit.
    case unknown
  }

  /// Command with "+", "=" or "-".
  public let zoomKeys: Result
  /// Command with "0".
  public let resetKey: Result

  public init(zoomKeys: Result, resetKey: Result) {
    self.zoomKeys = zoomKeys
    self.resetKey = resetKey
  }

  /// The state before any reading exists.
  public static let unknown = MenuReading(zoomKeys: .unknown, resetKey: .unknown)

  /// Classifies the key equivalents found in an app's menu bar.
  ///
  /// - Parameters:
  ///   - items: Every key equivalent that was read.
  ///   - complete: Whether the whole menu bar was read without an error,
  ///     a timeout or a depth limit.
  /// - Returns: `owns` for a key that was seen. A key that was not seen is
  ///   `free` only when the reading was complete.
  public static func classify(_ items: [MenuItemKey], complete: Bool) -> MenuReading {
    // Shift is part of the plain key only where it types the character:
    // "+" is Shift with "=" on most layouts. An item on Command-Shift-0 or
    // Command-Shift-minus leaves the plain key free. Counted as the plain
    // key, it would hand that key to an app that does nothing with it.
    let plain = items.filter { $0.command && !$0.control && !$0.option && (!$0.shift || $0.character == "+" || $0.character == "=") }
    let ownsZoom = plain.contains { ["+", "=", "-"].contains($0.character) }
    let ownsReset = plain.contains { $0.character == "0" }
    let missing: Result = complete ? .free : .unknown
    return MenuReading(zoomKeys: ownsZoom ? .owns : missing, resetKey: ownsReset ? .owns : missing)
  }
}

/// What a taken key does.
public enum ShortcutCommand: Equatable, Sendable {
  case zoomIn
  case zoomOut
  case reset
  /// The panic shortcut: put every window back.
  case restoreAll
}

/// What the event tap does with a key.
public enum ShortcutDecision: Equatable, Sendable {
  /// Not the tool's. The event is delivered untouched.
  case pass
  /// The app keeps Command-plus because it zooms itself. The event is
  /// delivered, and the interface may show its one-time hint.
  case passWithHint
  /// The tool takes the key and runs the command.
  case take(ShortcutCommand)
  /// A repeat of a key the tool takes. Swallowed, without running it again.
  case swallow
}

/// Everything the rule needs to know about the moment a key is pressed.
/// All of it is prepared ahead of time; the rule itself never waits.
public struct ShortcutContext: Equatable, Sendable {
  /// Whether an app is in front that could be zoomed.
  public let hasFrontmostApp: Bool
  /// The last reading of the frontmost app's menus.
  public let menus: MenuReading
  /// The user's choice for this app.
  public let owner: KeyOwner
  public let frontmostIsZoomed: Bool
  /// Whether any window is zoomed or still waits to be restored.
  public let anythingZoomed: Bool

  public init(hasFrontmostApp: Bool, menus: MenuReading, owner: KeyOwner, frontmostIsZoomed: Bool, anythingZoomed: Bool) {
    self.hasFrontmostApp = hasFrontmostApp
    self.menus = menus
    self.owner = owner
    self.frontmostIsZoomed = frontmostIsZoomed
    self.anythingZoomed = anythingZoomed
  }
}

/// Everything the event tap needs to judge a key for the app it is going
/// to, prepared ahead of time and replaced as a whole.
///
/// A key is judged by the rule of the app that receives it. That app is not
/// the one a notification said was in front a few milliseconds ago: an app
/// switch reaches the window server at once and the tool a moment later, and
/// a press in between would be judged by the app the user had already left.
/// The tap reads the event's own target instead — the process the window
/// server is delivering the key to — and this is what it needs to know of
/// that process. The judgment and the command that follows it then speak of
/// one and the same app, however the switches race.
public struct ShortcutFacts: Equatable, Sendable {
  /// The last reading of each app's menus, by process.
  public var readingsByPID: [Int32: MenuReading]
  /// Which bundle each running process is, learned when it appeared — long
  /// before it can come to the front, so no switch outruns it.
  public var bundleIDByPID: [Int32: String]
  /// The user's choice for each app that has one.
  public var ownersByBundleID: [String: KeyOwner]
  /// The processes that are zoomed.
  public var zoomedPIDs: Set<Int32>
  /// Whether any window is zoomed or still waits to be restored.
  public var anythingZoomed: Bool
  /// A debugging limit: the only app the keys work in.
  public var onlyApp: String?
  /// Whether the tool's own windows are the demo's, its keys the tool's.
  public var demoKeysForSelf: Bool

  public init(
    readingsByPID: [Int32: MenuReading] = [:], bundleIDByPID: [Int32: String] = [:], ownersByBundleID: [String: KeyOwner] = [:],
    zoomedPIDs: Set<Int32> = [], anythingZoomed: Bool = false, onlyApp: String? = nil, demoKeysForSelf: Bool = false
  ) {
    self.readingsByPID = readingsByPID
    self.bundleIDByPID = bundleIDByPID
    self.ownersByBundleID = ownersByBundleID
    self.zoomedPIDs = zoomedPIDs
    self.anythingZoomed = anythingZoomed
    self.onlyApp = onlyApp
    self.demoKeysForSelf = demoKeysForSelf
  }

  /// The rule's inputs for the app a key is going to.
  ///
  /// What is not known of the target is not guessed: an app whose menus were
  /// never read keeps its plain keys, because an unknown reading never lets
  /// the tool take one.
  ///
  /// - Parameters:
  ///   - pid: The process the key is being delivered to.
  ///   - selfPID: The tool's own process.
  public func context(targeting pid: Int32, selfPID: Int32) -> ShortcutContext {
    if pid == selfPID {
      // The tool's own windows: only the demo window is there to be zoomed,
      // and only while it is the window the keys go to. With Settings in
      // front of it the keys are Settings'.
      return ShortcutContext(
        hasFrontmostApp: demoKeysForSelf, menus: .unknown, owner: .tool,
        frontmostIsZoomed: zoomedPIDs.contains(pid), anythingZoomed: anythingZoomed)
    }
    let bundleID = bundleIDByPID[pid]
    let hasApp = onlyApp.map { $0 == bundleID } ?? true
    return ShortcutContext(
      hasFrontmostApp: hasApp, menus: readingsByPID[pid] ?? .unknown, owner: bundleID.flatMap { ownersByBundleID[$0] } ?? .automatic,
      frontmostIsZoomed: zoomedPIDs.contains(pid), anythingZoomed: anythingZoomed)
  }
}

/// Premise 6, as a pure function: who gets Command-plus.
///
/// - Plain keys (Command with "+", "=", "-", "0") belong to the tool only in
///   apps whose menus have no item for them, unless the user decided
///   otherwise for that app.
/// - The always-available set adds Control. Zoom in and out are always
///   taken. Reset is taken only when the frontmost app is zoomed, and the
///   panic shortcut only when something is zoomed, because Finder uses both
///   combinations (decision R5).
/// - Keys are matched by the character the keyboard produces, so the rule
///   holds on US and JIS layouts.
public enum ShortcutPolicy {
  /// Decides what to do with one key press.
  ///
  /// - Parameters:
  ///   - key: The key, with Command held.
  ///   - context: The frontmost app's state, prepared ahead of time.
  /// - Returns: Pass, take or swallow.
  ///
  /// ```swift
  /// let key = KeyStroke(character: "+", command: true)
  /// ShortcutPolicy.decide(key, context: context)  // .take(.zoomIn) in an app without its own ⌘ +
  /// ```
  public static func decide(_ key: KeyStroke, context: ShortcutContext) -> ShortcutDecision {
    // Without Command it is ordinary typing and none of the tool's business.
    guard key.command else { return .pass }
    guard let command = command(for: key.character) else { return .pass }

    let decision: ShortcutDecision
    if key.control && key.option {
      // Control-Option-Command-0 is the panic shortcut; nothing else is on this chord.
      decision = command == .reset && context.anythingZoomed ? .take(.restoreAll) : .pass
    } else if key.option {
      decision = .pass
    } else if key.control {
      decision = alwaysAvailable(command, context: context)
    } else {
      decision = plain(command, context: context)
    }

    // A held key repeats. The first press did the work; repeats are only kept from the app.
    if case .take = decision, key.isRepeat { return .swallow }
    return decision
  }

  /// Whether a key is one of the plain zoom keys: Command with plus, equals,
  /// minus or zero, and no other modifier. Whoever owns it.
  ///
  /// The event tap asks before it has the app's menus read again: Command-C
  /// is no reason to.
  public static func isPlainZoomKey(_ key: KeyStroke) -> Bool {
    key.command && !key.control && !key.option && command(for: key.character) != nil
  }

  /// The command a character stands for, if any.
  static func command(for character: String) -> ShortcutCommand? {
    switch character {
    case "+", "=": return .zoomIn
    case "-": return .zoomOut
    case "0": return .reset
    default: return nil
    }
  }

  /// Control-Command: always works for zoom in and out.
  private static func alwaysAvailable(_ command: ShortcutCommand, context: ShortcutContext) -> ShortcutDecision {
    guard context.hasFrontmostApp else { return .pass }
    // A reset with nothing to reset would only take the key from the app.
    if command == .reset { return context.frontmostIsZoomed ? .take(.reset) : .pass }
    return .take(command)
  }

  /// Command alone: the tool's only where the app has no item of its own.
  private static func plain(_ command: ShortcutCommand, context: ShortcutContext) -> ShortcutDecision {
    guard context.hasFrontmostApp else { return .pass }
    // The user gave every plain key to the app.
    if context.owner == .app { return .pass }
    if command == .reset {
      // Command-0 is judged by its own menu item, not by the zoom keys: an
      // app can have "Zoom In" on Command-plus and nothing on Command-0. It
      // is taken only while the app is zoomed and has no item of its own for
      // it; a reading that failed leaves it with the app.
      return context.frontmostIsZoomed && context.menus.resetKey == .free ? .take(.reset) : .pass
    }
    if context.owner == .tool { return .take(command) }
    switch context.menus.zoomKeys {
    case .free: return .take(command)
    case .owns: return command == .zoomIn ? .passWithHint : .pass
    // Not read yet, or the reading failed: never take a key on a guess.
    case .unknown: return .pass
    }
  }
}

/// Remembers the key the tool took, for as long as it is held down.
///
/// A held key repeats, and ``ShortcutPolicy/decide(_:context:)`` judges every
/// repeat by the state of that moment. What the first press did can change
/// that state: after a reset nothing is zoomed any more, and the rule alone
/// would hand the repeats of the very same press to the app in front. The
/// user has not let go of the key, so its repeats still belong to the press
/// the tool took. Kept by the event tap, on its own thread.
///
/// ```swift
/// var held = HeldShortcut()
/// held.resolve(press, ruled: .take(.reset))   // .take(.reset)
/// held.resolve(repeated, ruled: .pass)        // .swallow: the same press, still held
/// ```
public struct HeldShortcut: Equatable, Sendable {
  /// The press the tool took, while it can still repeat: the character, and
  /// the key on the keyboard when it is known.
  private var taken: (character: String, physicalKey: Int?)?

  public init() {}

  public static func == (left: HeldShortcut, right: HeldShortcut) -> Bool {
    left.taken?.character == right.taken?.character && left.taken?.physicalKey == right.taken?.physicalKey
  }

  /// What to do with a key, given what the rule says about it.
  ///
  /// - Parameters:
  ///   - key: The key press, or a repeat of one.
  ///   - decision: What ``ShortcutPolicy/decide(_:context:)`` says now.
  /// - Returns: `swallow` for a repeat of a press the tool took, and `pass`
  ///   for a repeat the rule would keep from the app although its press
  ///   went there; otherwise the rule's decision.
  public mutating func resolve(_ key: KeyStroke, ruled decision: ShortcutDecision) -> ShortcutDecision {
    if key.isRepeat {
      if let taken {
        // The key itself decides when it is known: with Shift let go, the key
        // that typed "+" goes on repeating as "=", and it is still the press
        // the tool took.
        let same = taken.physicalKey != nil && key.physicalKey != nil ? taken.physicalKey == key.physicalKey : taken.character == key.character
        if same { return .swallow }
      }
      // The press of this hold was not the tool's: it went to the app, and
      // the hold stays there, also when the rule would keep the key from
      // the app by now. That happens when the app's menus are read while
      // the key is down and it turns out to be free: the app would get the
      // press and lose its repeats.
      switch decision {
      case .take, .swallow: return .pass
      case .pass, .passWithHint: return decision
      }
    }
    // A new press: the key was released in between, so it is judged anew.
    if case .take = decision { taken = (key.character, key.physicalKey) } else { taken = nil }
    return decision
  }
}

/// Merges key presses that arrive while a zoom step is still running.
///
/// Rapid presses do not queue as separate steps: they fold into the last
/// value requested, so an in-between picture is never shown.
public struct IntentMerger: Equatable, Sendable {
  private var pending: [Int32: [ZoomAction]] = [:]

  public init() {}

  /// Whether presses are waiting for an app.
  public func hasPending(for pid: Int32) -> Bool {
    !(pending[pid] ?? []).isEmpty
  }

  /// Remembers a press that arrived while the app's step was running.
  public mutating func push(_ action: ZoomAction, for pid: Int32) {
    pending[pid, default: []].append(action)
  }

  /// Folds the waiting presses into one command and forgets them.
  ///
  /// - Parameters:
  ///   - pid: The app.
  ///   - appliedPercent: The percentage the finished step left the app at.
  /// - Returns: The single command that reaches the final value, or `nil`
  ///   when the presses cancel out.
  public mutating func merged(for pid: Int32, appliedPercent: Int) -> ZoomAction? {
    guard let actions = pending.removeValue(forKey: pid), !actions.isEmpty else { return nil }
    // One press needs no merging, and keeps its own meaning (a lone "in" at a
    // fitted maximum must be tried and refused, not treated as a repeat).
    if actions.count == 1 { return actions[0] }
    var percent = appliedPercent
    var repeatsZoomInAtTop = false
    for action in actions {
      switch action {
      case .zoomIn:
        if let next = ZoomSteps.next(above: percent) {
          percent = next
        } else {
          repeatsZoomInAtTop = true
        }
      case .zoomOut: percent = ZoomSteps.previous(below: percent) ?? ZoomSteps.base
      case .reset: percent = ZoomSteps.base
      case .percent(let value): percent = value
      case .exactPercent(let value): percent = value
      }
    }
    if percent == appliedPercent {
      // The presses cancel out, except "in" at the top, which is refused once.
      return repeatsZoomInAtTop && actions.last == .zoomIn ? .zoomIn : nil
    }
    if percent == ZoomSteps.base { return .reset }
    // One step in, all told: said as "in". At a fitted maximum (148% of a
    // requested 150%) the percentage would be the one the app already has on
    // record, and the engine takes a repeated percentage for done; "in" is
    // tried again, because the window may have been made larger since.
    if percent == ZoomSteps.next(above: appliedPercent) { return .zoomIn }
    return .percent(percent)
  }
}
