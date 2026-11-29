// Lists every window-server window of a process, on screen or not, and what Accessibility reports.
import AppKit
import ApplicationServices
let pid = pid_t(CommandLine.arguments[1])!
let all = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] ?? []
for w in all where (w[kCGWindowOwnerPID as String] as? pid_t) == pid {
  let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
  print("  cg window \(w[kCGWindowNumber as String] ?? "?") layer=\(w[kCGWindowLayer as String] ?? "?") onscreen=\(w[kCGWindowIsOnscreen as String] ?? 0) bounds=(\(Int(b["X"] ?? -1)),\(Int(b["Y"] ?? -1)) \(Int(b["Width"] ?? -1))x\(Int(b["Height"] ?? -1))) name=\(w[kCGWindowName as String] ?? "")")
}
let app = AXUIElementCreateApplication(pid)
var v: CFTypeRef?
let err = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &v)
let wins = (v as? [AXUIElement]) ?? []
print("  ax windows: error=\(err.rawValue) count=\(wins.count)")
for w in wins {
  var p: CFTypeRef?, s: CFTypeRef?
  AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &p)
  AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &s)
  var pt = CGPoint.zero, sz = CGSize.zero
  if let p { AXValueGetValue(p as! AXValue, .cgPoint, &pt) }
  if let s { AXValueGetValue(s as! AXValue, .cgSize, &sz) }
  print("  ax window frame=(\(Int(pt.x)),\(Int(pt.y)) \(Int(sz.width))x\(Int(sz.height)))")
}
var n: UInt32 = 0; CGGetOnlineDisplayList(0, nil, &n)
let loc = CGEvent(source: nil)?.location ?? .zero
let running = NSRunningApplication(processIdentifier: pid)
print("  displays=\(n) pointer=(\(Int(loc.x)),\(Int(loc.y))) app alive=\(running != nil) hidden=\(running?.isHidden ?? false) active=\(running?.isActive ?? false)")
