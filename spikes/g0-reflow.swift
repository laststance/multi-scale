// Gate G0 spike: does an app accept the smaller window each zoom step needs,
// and does its content re-lay out? Restores the original size at the end.
// Usage: swift g0-reflow.swift <bundle-id> <out-dir>
import AppKit
import ApplicationServices

let args = CommandLine.arguments
guard args.count >= 3 else { print("usage: g0-reflow.swift <bundle-id> <out-dir>"); exit(2) }
let bundleID = args[1], outDir = args[2]
guard AXIsProcessTrusted() else { print("AX_NOT_TRUSTED"); exit(3) }
guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID).first else { print("APP_NOT_RUNNING"); exit(4) }
let pid = app.processIdentifier
let axApp = AXUIElementCreateApplication(pid)

func windows() -> [AXUIElement] {
  var value: CFTypeRef?
  AXUIElementCopyAttributeValue(axApp, kAXWindowsAttribute as CFString, &value)
  return (value as? [AXUIElement]) ?? []
}
func size(_ w: AXUIElement) -> CGSize { var v: CFTypeRef?; AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &v); var s = CGSize.zero; if let v { AXValueGetValue(v as! AXValue, .cgSize, &s) }; return s }
func position(_ w: AXUIElement) -> CGPoint { var v: CFTypeRef?; AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &v); var p = CGPoint.zero; if let v { AXValueGetValue(v as! AXValue, .cgPoint, &p) }; return p }
func setSize(_ w: AXUIElement, _ s: CGSize) { var s = s; if let v = AXValueCreate(.cgSize, &s) { AXUIElementSetAttributeValue(w, kAXSizeAttribute as CFString, v) } }
func flag(_ w: AXUIElement, _ name: String) -> Bool { var v: CFTypeRef?; AXUIElementCopyAttributeValue(w, name as CFString, &v); return (v as? Bool) ?? false }
func windowID() -> CGWindowID? {
  let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
  for w in list where (w[kCGWindowOwnerPID as String] as? pid_t) == pid && (w[kCGWindowLayer as String] as? Int) == 0 {
    if let n = w[kCGWindowNumber as String] as? CGWindowID { return n }
  }
  return nil
}
func shot(_ name: String) {
  guard let id = windowID() else { print("  (no on-screen window; screenshot skipped)"); return }
  let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
  p.arguments = ["-x", "-o", "-l\(id)", "\(outDir)/\(name).png"]
  try? p.run(); p.waitUntilExit()
}

var tries = 0
while windows().isEmpty && tries < 20 { Thread.sleep(forTimeInterval: 0.5); tries += 1 }
guard let win = windows().first else { print("NO_WINDOW"); exit(5) }
print("APP \(bundleID) pid=\(pid) windows=\(windows().count) fullscreen=\(flag(win, "AXFullScreen")) minimized=\(flag(win, kAXMinimizedAttribute as String))")
let origin = position(win), original = size(win)
print("ORIGINAL pos=(\(Int(origin.x)),\(Int(origin.y))) size=\(Int(original.width))x\(Int(original.height))")
shot("g0-100")
var largest = 1.0
for z in [1.10, 1.25, 1.50, 1.75] {
  let want = CGSize(width: (original.width / z).rounded(), height: (original.height / z).rounded())
  setSize(win, want); Thread.sleep(forTimeInterval: 0.8)
  let got = size(win)
  let ok = abs(got.width - want.width) <= 1 && abs(got.height - want.height) <= 1
  if ok { largest = z }
  print(String(format: "z=%.2f want=%dx%d got=%dx%d %@", z, Int(want.width), Int(want.height), Int(got.width), Int(got.height), ok ? "ACCEPTED" : "CLAMPED"))
  if z == 1.25 || z == 1.50 { shot("g0-\(Int(z * 100))") }
}
setSize(win, original); Thread.sleep(forTimeInterval: 0.8)
let back = size(win)
print("RESTORED size=\(Int(back.width))x\(Int(back.height)) exact=\(back == original)")
print(String(format: "LARGEST_ACCEPTED_STEP: %.0f%% for a %dx%d window", largest * 100, Int(original.width), Int(original.height)))
