// Spike: does a capture stream that is stopped leave pipes open in replayd, the
// capture service of macOS? ScreenCaptureKit alone: no virtual display, and
// nothing of multi-scale. One small stream of the main display per round.
//
// Usage: swift replayd-pipes.swift <order> [rounds]
//   plain        start, stop
//   overtaking   start, a new filter, and the stop right behind it, without waiting for the filter's answer
//   waiting      start, a new filter, the stop once the filter was answered
// Prints how many pipes replayd holds before and after. Needs Screen Recording
// for the terminal. A stream costs replayd nine pipes while it runs; replayd
// may hold 256 files, and with none left no capture on the Mac delivers a frame.
//
// Result on macOS 26.5.2 (2026-11-29, five rounds each): "plain" and "waiting"
// left none; "overtaking" left 45, nine per round, also after this process had
// ended. See docs/gates.md, "The pipes of the capture service".
import CoreMedia
import Darwin
import Foundation
import ScreenCaptureKit

/// How many pipes replayd holds open, or nil when that cannot be read.
func pipesOfCaptureService() -> Int? {
  var all = [pid_t](repeating: 0, count: 8192)
  let listed = proc_listallpids(&all, Int32(MemoryLayout<pid_t>.stride * all.count))
  guard listed > 0 else { return nil }
  let service = all.prefix(Int(listed)).first { pid in
    guard pid > 0 else { return false }
    var name = [CChar](repeating: 0, count: 256)
    return proc_name(pid, &name, UInt32(name.count)) > 0 && String(cString: name) == "replayd"
  }
  guard let service else { return 0 }
  let size = proc_pidinfo(service, PROC_PIDLISTFDS, 0, nil, 0)
  guard size > 0 else { return nil }
  let room = Int(size) / MemoryLayout<proc_fdinfo>.stride + 64
  var files = [proc_fdinfo](repeating: proc_fdinfo(), count: room)
  let used = proc_pidinfo(service, PROC_PIDLISTFDS, 0, &files, Int32(MemoryLayout<proc_fdinfo>.stride * room))
  guard used > 0 else { return nil }
  return files.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride).filter { $0.proc_fdtype == UInt32(PROX_FDTYPE_PIPE) }.count
}

final class Frames: NSObject, SCStreamOutput, SCStreamDelegate {
  func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {}
  func stream(_ stream: SCStream, didStopWithError error: Error) {}
}

/// Runs a call that reports its end, and waits for that.
///
/// A call that fails, or does not report within five seconds, ends the
/// whole run: the numbers of a round that did not do what its name says
/// would be read as a result. "waiting" in particular must not go on to
/// the stop before the filter was answered.
func wait(_ what: String, _ call: (@escaping (Error?) -> Void) -> Void) {
  let done = DispatchSemaphore(value: 0)
  var failure: Error?
  call { error in
    failure = error
    done.signal()
  }
  guard done.wait(timeout: .now() + 5) == .success else {
    print("INVALID_RUN: \(what) did not report within 5 seconds; no result")
    exit(4)
  }
  if let failure {
    print("INVALID_RUN: \(what) failed: \(failure.localizedDescription); no result")
    exit(4)
  }
}

let order = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "overtaking"
let rounds = CommandLine.arguments.count > 2 ? Int(CommandLine.arguments[2]) ?? 5 : 5
guard ["plain", "overtaking", "waiting"].contains(order) else {
  print("usage: replayd-pipes.swift plain|overtaking|waiting [rounds]")
  exit(2)
}

var content: SCShareableContent?
let listed = DispatchSemaphore(value: 0)
SCShareableContent.getExcludingDesktopWindows(false, onScreenWindowsOnly: true) { found, _ in
  content = found
  listed.signal()
}
_ = listed.wait(timeout: .now() + 5)
guard let content, let display = content.displays.first(where: { $0.displayID == CGMainDisplayID() }) else {
  print("NO_DISPLAY_TO_CAPTURE (is Screen Recording allowed for this terminal?)")
  exit(3)
}
// Another filter of the same display: it leaves one window out.
let other = SCContentFilter(display: display, excludingWindows: Array(content.windows.prefix(1)))
let queue = DispatchQueue(label: "frames")
let before = pipesOfCaptureService()

for _ in 0..<rounds {
  let configuration = SCStreamConfiguration()
  configuration.width = 320
  configuration.height = 200
  let output = Frames()
  let stream = SCStream(filter: SCContentFilter(display: display, excludingWindows: []), configuration: configuration, delegate: output)
  try? stream.addStreamOutput(output, type: .screen, sampleHandlerQueue: queue)
  wait("the start of the capture") { stream.startCapture(completionHandler: $0) }
  usleep(400_000)
  switch order {
  case "overtaking":
    stream.updateContentFilter(other) { _ in }
    stream.stopCapture { _ in }
    usleep(500_000)
  case "waiting":
    wait("the new filter") { stream.updateContentFilter(other, completionHandler: $0) }
    wait("the stop of the capture") { stream.stopCapture(completionHandler: $0) }
  default:
    wait("the stop of the capture") { stream.stopCapture(completionHandler: $0) }
  }
}
usleep(1_500_000)
let after = pipesOfCaptureService()
print("\(order), \(rounds) rounds: replayd held \(before.map(String.init) ?? "?") pipes before and \(after.map(String.init) ?? "?") after")
