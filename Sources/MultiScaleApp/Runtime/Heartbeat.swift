import Foundation
import MultiScaleCore

/// Tells the keeper that the agent is alive and useful (decisions R7 and R26).
///
/// While something is zoomed the keeper watches for beats; ten seconds of
/// silence make it end the agent and put the windows back. A beat is sent
/// only while the main thread and the engine answer and the event tap is on,
/// because an agent that hangs in any of the three leaves zoomed windows that
/// nobody can reach.
final class Heartbeat {
  /// How often the threads are asked and a beat is sent.
  static let interval: TimeInterval = 2

  private let runtime: AgentRuntime
  private let tapIsEnabled: () -> Bool
  private let queue = DispatchQueue(label: "io.laststance.multi-scale.heartbeat", qos: .utility)
  private var timer: DispatchSourceTimer?
  private let lock = NSLock()
  // Guarded by `lock`.
  private var mainAnsweredAt: TimeInterval = 0
  private var engineAnsweredAt: TimeInterval = 0
  private var armed = false
  /// `MULTI_SCALE_NO_WATCHDOG=1` keeps the watch off, for a debugger.
  private let disabled = ProcessInfo.processInfo.environment["MULTI_SCALE_NO_WATCHDOG"] == "1"

  init(runtime: AgentRuntime, tapIsEnabled: @escaping () -> Bool) {
    self.runtime = runtime
    self.tapIsEnabled = tapIsEnabled
  }

  /// Arms the keeper's watch while something is zoomed and disarms it when
  /// nothing is. Called on the engine queue with every change of the state.
  func update(zoomed: Bool) {
    guard !disabled else { return }
    lock.lock()
    let change = zoomed != armed
    armed = zoomed
    lock.unlock()
    guard change else { return }
    queue.async { [self] in
      if zoomed {
        // Both threads count as alive at the moment the watch starts.
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        mainAnsweredAt = now
        engineAnsweredAt = now
        lock.unlock()
        _ = try? runtime.keeper.request(.arm)
        start()
      } else {
        stop()
        _ = try? runtime.keeper.request(.disarm)
      }
    }
  }

  private func start() {
    guard timer == nil else { return }
    let timer = DispatchSource.makeTimerSource(queue: queue)
    timer.schedule(deadline: .now(), repeating: Self.interval)
    timer.setEventHandler { [weak self] in self?.tick() }
    timer.resume()
    self.timer = timer
  }

  private func stop() {
    timer?.cancel()
    timer = nil
  }

  private func tick() {
    // Ask both threads; their answers are counted at the next tick.
    DispatchQueue.main.async { [self] in
      lock.lock()
      mainAnsweredAt = ProcessInfo.processInfo.systemUptime
      lock.unlock()
    }
    runtime.engineQueue.async { [self] in
      lock.lock()
      engineAnsweredAt = ProcessInfo.processInfo.systemUptime
      lock.unlock()
    }
    lock.lock()
    let main = mainAnsweredAt
    // A busy queue cannot answer the question, but it shows that it works.
    let engine = max(engineAnsweredAt, EngineProgress.lastMark)
    lock.unlock()
    let alive = HeartbeatRule.shouldBeat(
      now: ProcessInfo.processInfo.systemUptime, mainAnsweredAt: main, engineAnsweredAt: engine, tapEnabled: tapIsEnabled())
    // The keeper watches again after a lost connection, alive or not: only
    // then can it end an agent that hangs (see ``KeeperClient/keepWatched()``).
    runtime.keeper.keepWatched()
    if alive { runtime.keeper.beat() }
  }
}

/// When the engine's queue last got something done.
///
/// The heartbeat asks the engine's queue to answer, and a queue that is busy
/// cannot. Busy is not hanging: a step over an app that does not answer waits
/// a second for every request, and with enough windows that is longer than
/// the keeper's patience, which would end a healthy agent. So every request
/// to an app or to the keeper that comes back, answered or timed out, counts
/// as a sign of life. A queue that really hangs marks nothing, and is ended
/// as before (decision R7).
enum EngineProgress {
  /// Set on the engine's queue by ``AgentRuntime``: only work on that queue counts.
  static let queueKey = DispatchSpecificKey<Bool>()
  private static let lock = NSLock()
  // Guarded by `lock`.
  nonisolated(unsafe) private static var last: TimeInterval = 0

  /// Notes that something was done. Does nothing on any other queue, so the
  /// interface's own requests to apps never speak for a hanging engine.
  static func mark() {
    guard DispatchQueue.getSpecific(key: queueKey) == true else { return }
    lock.lock()
    last = ProcessInfo.processInfo.systemUptime
    lock.unlock()
  }

  /// The system uptime of the last mark, 0 before the first.
  static var lastMark: TimeInterval {
    lock.lock()
    defer { lock.unlock() }
    return last
  }
}
