import CoreGraphics
import MultiScaleCore

/// A presenter that shows nothing.
///
/// Restore-only mode uses it: it only puts windows back, so it needs neither
/// stills nor a live picture, and therefore no Screen Recording permission.
final class NullPresentation: PresentationPort {
  func cover(_ windows: [CoverRequest]) throws {}
  func uncover() {}
  func settle() {}

  func prepare(level _: LevelSnapshot) {}
  func present(level: LevelSnapshot, revealing: [WindowID]) throws {}
  func dismiss(level: LevelKey) {}
}

/// A pointer port for a process that runs no event tap.
///
/// Restore-only mode has no bridge session of its own. Before a level's
/// display is removed it returns the pointer to its mapped place when the
/// crashed agent left it on that display.
final class RestoringPointer: PointerPort {
  private let levels: [LevelRecord]

  /// - Parameter levels: The levels recorded in the journal.
  init(levels: [LevelRecord]) {
    self.levels = levels
  }

  /// No event tap runs here: this process only puts windows back.
  var isRunning: Bool { false }

  func leave(level key: LevelKey) {
    guard let record = levels.first(where: { $0.key == key }), let location = CGEvent(source: nil)?.location,
      record.geometry.virtualBounds.contains(location)
    else { return }
    // The user last saw the cursor at this place on the real display.
    let onScreen = record.geometry.toReal(location)
    CGWarpMouseCursorPosition(onScreen)
    CGAssociateMouseAndMouseCursorPosition(1)
  }
}
