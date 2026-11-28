// Shows the desktops (Spaces) each display has and which one holds a given window. Private CGS calls, read-only.
import AppKit
@_silgen_name("CGSMainConnectionID") func CGSMainConnectionID() -> Int32
@_silgen_name("CGSCopyManagedDisplaySpaces") func CGSCopyManagedDisplaySpaces(_ cid: Int32) -> CFArray
@_silgen_name("CGSCopySpacesForWindows") func CGSCopySpacesForWindows(_ cid: Int32, _ mask: Int32, _ wids: CFArray) -> CFArray
let cid = CGSMainConnectionID()
let displays = CGSCopyManagedDisplaySpaces(cid) as? [[String: Any]] ?? []
for d in displays {
  let current = (d["Current Space"] as? [String: Any])?["ManagedSpaceID"] ?? "?"
  let spaces = (d["Spaces"] as? [[String: Any]] ?? []).map { "\($0["ManagedSpaceID"] ?? "?")(type \($0["type"] ?? "?"))" }
  print("  display \(String(describing: d["Display Identifier"] ?? "?").prefix(13)) current=\(current) spaces=\(spaces)")
}
for arg in CommandLine.arguments.dropFirst() {
  if let wid = Int(arg) {
    let s = CGSCopySpacesForWindows(cid, 7, [wid] as CFArray) as? [Int] ?? []
    print("  window \(wid) is on spaces \(s)")
  }
}
