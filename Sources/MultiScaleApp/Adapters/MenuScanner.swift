import ApplicationServices
import Foundation
import MultiScaleCore

/// Reads which apps have a menu item on the zoom keys.
///
/// Reading a menu bar through Accessibility takes 75 to 558 ms (measured), so
/// no key waits for it: an app's menus are read in the background when the
/// app comes to the front, and the result is kept (decision R6). A reading
/// older than a minute is renewed, also in the background, when a plain zoom
/// key is pressed; that key is still judged by the old reading. Until a
/// reading exists the answer is "unknown", which leaves the plain keys with
/// the app (decision R33).
final class MenuScanner {
  /// Called off the main thread when an app's reading arrived.
  var onReading: ((Int32, MenuReading) -> Void)?

  /// How long a reading is trusted. Menus change when an app changes its mode.
  static let lifetime: TimeInterval = 60
  /// A reading stops after this many elements (menus and their items) and
  /// counts as incomplete.
  static let itemLimit = 5000
  /// How deep a menu bar is followed: bar, bar item, menu, item, submenu, item.
  static let depthLimit = 8

  private struct Entry {
    let reading: MenuReading
    let at: Date
  }

  private let lock = NSLock()
  private var readings: [Int32: Entry] = [:]
  /// The reading that is under way for a process, by the generation it was
  /// started in.
  private var running: [Int32: Int] = [:]
  /// How often a process number was forgotten. A reading that was started
  /// before the last time belongs to a process that ended: macOS can give
  /// the number to another app, which must not get that app's keys.
  private var generations: [Int32: Int] = [:]
  private let queue = DispatchQueue(label: "io.laststance.multi-scale.menus", qos: .utility)

  /// The last reading of an app's menus, or "unknown".
  func reading(for pid: Int32) -> MenuReading {
    lock.lock()
    defer { lock.unlock() }
    return readings[pid]?.reading ?? .unknown
  }

  /// Every reading there is, by process. The shortcut facts the event tap
  /// works with are replaced as a whole, so they are read as a whole.
  func allReadings() -> [Int32: MenuReading] {
    lock.lock()
    defer { lock.unlock() }
    return readings.mapValues { $0.reading }
  }

  /// Whether an app's menus are being read right now.
  func isScanning(pid: Int32) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    return running[pid] != nil
  }

  /// Reads an app's menus in the background unless a fresh reading exists.
  func scan(pid: Int32) {
    lock.lock()
    let fresh = readings[pid].map { Date().timeIntervalSince($0.at) < Self.lifetime && $0.reading != .unknown } ?? false
    let busy = running[pid] != nil
    let generation = generations[pid, default: 0]
    if !fresh, !busy { running[pid] = generation }
    lock.unlock()
    guard !fresh, !busy else { return }

    queue.async { [self] in
      let reading = Self.read(pid: pid)
      lock.lock()
      // A reading of a process that was forgotten meanwhile is thrown away,
      // and it does not end a newer reading for the same number.
      let current = generations[pid, default: 0] == generation
      if current { readings[pid] = Entry(reading: reading, at: Date()) }
      if running[pid] == generation { running[pid] = nil }
      lock.unlock()
      if current { onReading?(pid, reading) }
    }
  }

  /// Forgets an app that ended, with a reading of it that is still under way.
  func forget(pid: Int32) {
    lock.lock()
    readings[pid] = nil
    running[pid] = nil
    generations[pid, default: 0] += 1
    lock.unlock()
  }

  /// Walks an app's menu bar and classifies its key equivalents.
  private static func read(pid: Int32) -> MenuReading {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)
    var items: [MenuItemKey] = []
    var count = 0
    var complete = true
    // No menu bar, or no answer: either way nothing is known about the app's keys.
    guard let bar = attribute(app, kAXMenuBarAttribute, complete: &complete), CFGetTypeID(bar) == AXUIElementGetTypeID() else {
      return .unknown
    }
    // The cast cannot fail: the type was checked above.
    walk(bar as! AXUIElement, depth: 0, items: &items, count: &count, complete: &complete)
    return MenuReading.classify(items, complete: complete)
  }

  private static func walk(_ element: AXUIElement, depth: Int, items: inout [MenuItemKey], count: inout Int, complete: inout Bool) {
    // A menu deeper than the limit, or a failed read, makes the reading incomplete.
    guard depth <= depthLimit else {
      complete = false
      return
    }
    // The limit set on the app's element is not relied on for its children:
    // each element that is asked gets the limit itself.
    AXUIElementSetMessagingTimeout(element, accessibilityTimeLimit)
    var value: CFTypeRef?
    let status = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &value)
    guard status == .success || status == .noValue || status == .attributeUnsupported else {
      complete = false
      return
    }
    for child in (value as? [AXUIElement]) ?? [] {
      // A reading that is already incomplete is of no use, and an app that
      // stopped answering would cost a full time limit for every item left.
      guard complete else { return }
      guard count < itemLimit else {
        complete = false
        return
      }
      AXUIElementSetMessagingTimeout(child, accessibilityTimeLimit)
      // Every element costs a question to the app, whatever it is: each one
      // counts against the limit, not only the items.
      count += 1
      if attribute(child, kAXRoleAttribute, complete: &complete) as? String == kAXMenuItemRole as String {
        // Only the zoom keys are kept; no other key equivalent is stored.
        if let character = attribute(child, kAXMenuItemCmdCharAttribute, complete: &complete) as? String,
          ["+", "=", "-", "0"].contains(character)
        {
          // The mask: bit 0 Shift, bit 1 Option, bit 2 Control, bit 3 "no Command".
          let answered = complete
          let mask = attribute(child, kAXMenuItemCmdModifiersAttribute, complete: &complete) as? Int
          // An item whose modifiers the app did not say is not "plain
          // Command": it may be Option-Command-plus, and counted as plain it
          // would leave the key with an app that does not zoom with it. An
          // item without the attribute has no modifier but Command.
          if complete == answered {
            let bits = mask ?? 0
            items.append(
              MenuItemKey(character: character, command: bits & 8 == 0, control: bits & 4 != 0, option: bits & 2 != 0, shift: bits & 1 != 0))
          }
        }
      }
      // An item that could not be read may be the one that owns a zoom key.
      guard complete else { return }
      walk(child, depth: depth + 1, items: &items, count: &count, complete: &complete)
    }
  }

  /// One attribute of a menu element.
  ///
  /// "The element has no such attribute" and "the app did not answer" are two
  /// things. The first is an answer. After the second, what the app would
  /// have said is unknown, so the reading is marked incomplete: a reading
  /// that only looks complete would say "no item owns Command-plus" about an
  /// item nobody read, and the tool would take a key that belongs to the app.
  ///
  /// - Parameters:
  ///   - element: The menu, or an item of it.
  ///   - name: The attribute.
  ///   - complete: Set to `false` when the app did not answer.
  private static func attribute(_ element: AXUIElement, _ name: String, complete: inout Bool) -> CFTypeRef? {
    var value: CFTypeRef?
    switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
    case .success:
      return value
    case .noValue, .attributeUnsupported:
      return nil
    default:
      complete = false
      return nil
    }
  }
}
