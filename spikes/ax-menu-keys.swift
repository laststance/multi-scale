// Probe for the shortcut rule: which running apps have a menu item for
// Command with "+", "=", "-" or "0", and how long does reading the menus take?
// Usage: swift ax-menu-keys.swift <bundle-id> [<bundle-id> ...]
import AppKit
import ApplicationServices

guard AXIsProcessTrusted() else { print("AX_NOT_TRUSTED"); exit(3) }

func attribute(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
  var value: CFTypeRef?
  return AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success ? value : nil
}

func children(_ element: AXUIElement) -> [AXUIElement] {
  (attribute(element, kAXChildrenAttribute as String) as? [AXUIElement]) ?? []
}

/// Describes the modifier mask AX reports for a menu item's key equivalent.
/// Bit 0 Shift, bit 1 Option, bit 2 Control, bit 3 "no Command".
func modifiers(_ mask: Int) -> String {
  var parts: [String] = []
  if mask & 4 != 0 { parts.append("ctrl") }
  if mask & 2 != 0 { parts.append("opt") }
  if mask & 1 != 0 { parts.append("shift") }
  if mask & 8 == 0 { parts.append("cmd") }
  return parts.joined(separator: "+")
}

var itemCount = 0
var hits: [String] = []

func walk(_ element: AXUIElement, path: String, depth: Int) {
  // Menus nest: bar -> bar item -> menu -> item -> submenu -> item.
  guard depth <= 8 else { return }
  for child in children(element) {
    let title = (attribute(child, kAXTitleAttribute as String) as? String) ?? ""
    let role = (attribute(child, kAXRoleAttribute as String) as? String) ?? ""
    if role == (kAXMenuItemRole as String) {
      itemCount += 1
      let char = (attribute(child, kAXMenuItemCmdCharAttribute as String) as? String) ?? ""
      let mask = (attribute(child, kAXMenuItemCmdModifiersAttribute as String) as? Int) ?? 0
      if ["+", "=", "-", "0"].contains(char) {
        hits.append("  \(modifiers(mask))+\"\(char)\"  \(path) > \(title)")
      }
    }
    walk(child, path: title.isEmpty ? path : (path.isEmpty ? title : "\(path) > \(title)"), depth: depth + 1)
  }
}

for bundleID in CommandLine.arguments.dropFirst() {
  guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else {
    print("\(bundleID): NOT_RUNNING")
    continue
  }
  let axApp = AXUIElementCreateApplication(app.processIdentifier)
  AXUIElementSetMessagingTimeout(axApp, 2.0)
  itemCount = 0
  hits = []
  let start = Date()
  if let bar = attribute(axApp, kAXMenuBarAttribute as String) {
    walk(bar as! AXUIElement, path: "", depth: 0)
  }
  let ms = Int(Date().timeIntervalSince(start) * 1000)
  print("\(bundleID): items=\(itemCount) scan=\(ms)ms zoom-key items=\(hits.count)")
  hits.forEach { print($0) }
}
