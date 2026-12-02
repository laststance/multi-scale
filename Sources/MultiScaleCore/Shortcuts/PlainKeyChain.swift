/// Follows, per app, whether a chain of folded key presses is a plain
/// Command-plus zoom-in from beginning to end (issue #16).
///
/// A burst of presses folds into one step, and the step's last action is the
/// merged one — a percentage, not "zoom in". Whether the chain began with a
/// plain key the tool took can therefore not be read off the step's action:
/// it is accumulated here as the presses arrive, per app, so a reply for one
/// app can never consume another app's fact either.
public struct PlainKeyChain: Equatable, Sendable {
  private var chains: [Int32: Bool] = [:]

  public init() {}

  /// Notes that a step begins for an app with a press.
  ///
  /// - Parameters:
  ///   - pid: The app the step is for.
  ///   - plainKey: Whether the press is a plain key the tool took.
  ///   - action: What the press asks for.
  public mutating func begin(for pid: Int32, plainKey: Bool, action: ZoomAction) {
    chains[pid] = plainKey && action == .zoomIn
  }

  /// Folds a press that arrived while the app's step was running into the chain.
  /// A chain stays a plain zoom-in only while every press of it is one.
  public mutating func fold(for pid: Int32, plainKey: Bool, action: ZoomAction) {
    guard let chain = chains[pid] else { return }
    chains[pid] = chain && plainKey && action == .zoomIn
  }

  /// Reads the chain as the step ends and forgets it.
  ///
  /// - Returns: Whether the whole chain was plain Command-plus zoom-in presses.
  public mutating func end(for pid: Int32) -> Bool {
    chains.removeValue(forKey: pid) ?? false
  }
}
