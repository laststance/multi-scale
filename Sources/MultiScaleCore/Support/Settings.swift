import Foundation

/// Who answers Command-plus, Command-minus and Command-0 in an app.
public enum KeyOwner: String, Codable, Sendable, CaseIterable {
  /// The tool takes the keys unless the app's menus have their own.
  case automatic
  /// The tool always takes the keys in this app.
  case tool
  /// The app always keeps the keys; Control-Command still zooms it.
  case app
}

/// What the tool remembers about one app, keyed by bundle id.
public struct AppSettings: Equatable, Codable, Sendable {
  /// The app's name when it was last seen, for the Settings table.
  public var name: String
  /// The step the user asked for. 100 means "not zoomed".
  public var step: Int
  public var keyOwner: KeyOwner
  /// Whether "⌘ + now zooms X" was already shown for this app.
  public var takeoverNoticeShown: Bool
  /// Whether "X zooms itself" was already shown for this app.
  public var selfZoomHintShown: Bool

  public init(
    name: String, step: Int = ZoomSteps.base, keyOwner: KeyOwner = .automatic, takeoverNoticeShown: Bool = false,
    selfZoomHintShown: Bool = false
  ) {
    self.name = name
    self.step = step
    self.keyOwner = keyOwner
    self.takeoverNoticeShown = takeoverNoticeShown
    self.selfZoomHintShown = selfZoomHintShown
  }

  private enum CodingKeys: String, CodingKey {
    case name, step, keyOwner, takeoverNoticeShown, selfZoomHintShown
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    name = try values.decodeIfPresent(String.self, forKey: .name) ?? ""
    step = try values.decodeIfPresent(Int.self, forKey: .step) ?? ZoomSteps.base
    keyOwner = try values.decodeIfPresent(KeyOwner.self, forKey: .keyOwner) ?? .automatic
    takeoverNoticeShown = try values.decodeIfPresent(Bool.self, forKey: .takeoverNoticeShown) ?? false
    selfZoomHintShown = try values.decodeIfPresent(Bool.self, forKey: .selfZoomHintShown) ?? false
  }

  /// Whether the entry still says anything. Empty entries are removed.
  public var isDefault: Bool {
    step == ZoomSteps.base && keyOwner == .automatic && !takeoverNoticeShown && !selfZoomHintShown
  }
}

/// Everything the tool remembers between launches.
public struct Settings: Equatable, Codable, Sendable {
  public static let currentSchema = 1

  public var schema: Int
  /// Per app, keyed by bundle id.
  public var apps: [String: AppSettings]
  public var showHUD: Bool
  /// Whether to show "X zooms itself" once per app.
  public var showSelfZoomHint: Bool
  /// Whether pointer movement inside a zoomed window is slowed by the zoom so
  /// that the cursor's speed on screen does not change.
  public var pointerSpeedCompensation: Bool
  /// Whether the first-run demo was finished.
  public var setupCompleted: Bool

  public init(
    apps: [String: AppSettings] = [:], showHUD: Bool = true, showSelfZoomHint: Bool = true,
    pointerSpeedCompensation: Bool = true, setupCompleted: Bool = false
  ) {
    self.schema = Self.currentSchema
    self.apps = apps
    self.showHUD = showHUD
    self.showSelfZoomHint = showSelfZoomHint
    self.pointerSpeedCompensation = pointerSpeedCompensation
    self.setupCompleted = setupCompleted
  }

  private enum CodingKeys: String, CodingKey {
    case schema, apps, showHUD, showSelfZoomHint, pointerSpeedCompensation, setupCompleted
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? 1
    apps = try values.decodeIfPresent([String: AppSettings].self, forKey: .apps) ?? [:]
    showHUD = try values.decodeIfPresent(Bool.self, forKey: .showHUD) ?? true
    showSelfZoomHint = try values.decodeIfPresent(Bool.self, forKey: .showSelfZoomHint) ?? true
    pointerSpeedCompensation = try values.decodeIfPresent(Bool.self, forKey: .pointerSpeedCompensation) ?? true
    setupCompleted = try values.decodeIfPresent(Bool.self, forKey: .setupCompleted) ?? false
  }

  /// The remembered step of an app, 100 when none.
  public func step(for bundleID: String) -> Int {
    apps[bundleID]?.step ?? ZoomSteps.base
  }

  /// Changes one app's settings and drops the entry when nothing is left in it.
  ///
  /// - Parameters:
  ///   - bundleID: The app.
  ///   - name: Its current name, stored for the Settings table.
  ///   - change: The edit to make.
  public mutating func update(_ bundleID: String, name: String, _ change: (inout AppSettings) -> Void) {
    var entry = apps[bundleID] ?? AppSettings(name: name)
    if !name.isEmpty { entry.name = name }
    change(&entry)
    apps[bundleID] = entry.isDefault ? nil : entry
  }
}

/// Where the settings are kept. A protocol so that unit tests use memory.
public protocol SettingsStore: AnyObject {
  /// Reads the settings. A missing or damaged file gives the defaults.
  func load() -> Settings
  func save(_ settings: Settings) throws
}

/// The settings as a JSON file with mode 0600.
public final class FileSettingsStore: SettingsStore {
  private let url: URL
  /// The locked state directory when this process owns it. Writes through it
  /// cannot land in a replacement directory that later takes its path.
  private let pinnedDirectory: PinnedStateDirectory?
  /// Test seam: a replacement can arrive deterministically after inspection.
  private let afterPinnedInspection: (() -> Void)?
  /// Test seam: preservation of unreadable settings can fail deterministically.
  private let writeUnreadablePreservation: ((Data, String, Int32) throws -> Void)?
  /// Test seam: runs inside the locked save immediately before the write.
  private let beforePinnedSaveWrite: (() -> Void)?
  /// Test seam: runs inside the locked save immediately before the merge write
  /// a foreign edit makes necessary.
  private let beforeMergeWrite: (() -> Void)?

  /// - Parameters:
  ///   - url: The settings file, normally ``PathLayout/settingsURL``.
  ///   - pinnedDirectory: The directory whose agent lock this process holds, when it holds one.
  public init(url: URL, pinnedDirectory: PinnedStateDirectory? = nil) {
    self.url = url
    self.pinnedDirectory = pinnedDirectory
    afterPinnedInspection = nil
    writeUnreadablePreservation = nil
    beforePinnedSaveWrite = nil
    beforeMergeWrite = nil
  }

  init(
    url: URL, pinnedDirectory: PinnedStateDirectory, afterPinnedInspection: (() -> Void)? = nil,
    writeUnreadablePreservation: ((Data, String, Int32) throws -> Void)? = nil,
    beforePinnedSaveWrite: (() -> Void)? = nil,
    beforeMergeWrite: (() -> Void)? = nil
  ) {
    self.url = url
    self.pinnedDirectory = pinnedDirectory
    self.afterPinnedInspection = afterPinnedInspection
    self.writeUnreadablePreservation = writeUnreadablePreservation
    self.beforePinnedSaveWrite = beforePinnedSaveWrite
    self.beforeMergeWrite = beforeMergeWrite
  }

  /// Whether ``load()`` answered with the defaults although a file is there,
  /// or may be: its folder was gone, with the volume that holds it. What that
  /// file holds is then not in the settings a save would write.
  private var answeredWithDefaults = false
  /// The understandable settings this store last read or wrote. A save can
  /// then tell an edit made from them apart from choices restored meanwhile.
  private var lastReadableSettings: Settings?
  /// The snapshot the caller last submitted successfully. A merged write can
  /// know more than the caller's copy; the next edit still descends from what
  /// the caller had, unless the caller reads the merged settings again.
  private var lastSubmittedSettings: Settings?

  public func load() -> Settings {
    if let pinnedDirectory {
      var fileIsThere = false
      var decoded: Settings?
      do {
        if let data = try pinnedDirectory.withUsableFileDescriptor({ directory in
          do {
            return try AtomicFile.dataIfPresent(named: url.lastPathComponent, inDirectory: directory)
          } catch let error as POSIXError where error.code == .EFBIG {
            // Affected versions could write valid settings just beyond the
            // normal input ceiling. Recovery reads them with a larger hard bound.
            return try AtomicFile.recoveryDataIfPresent(named: url.lastPathComponent, inDirectory: directory)
          }
        }) {
          fileIsThere = true
          decoded = try? JSONDecoder().decode(Settings.self, from: data)
        }
      } catch {
        // An existing but unreadable file, and an answer the volume cannot
        // give, both mean the defaults in memory are not authoritative.
        fileIsThere = true
      }
      guard let decoded else {
        answeredWithDefaults = fileIsThere
        // This is the snapshot the caller actually received, even when it is
        // only the defaults because the file could not be read.
        lastSubmittedSettings = Settings()
        // A file known to be absent is an understandable empty baseline.
        if !fileIsThere { lastReadableSettings = Settings() }
        return Settings()
      }
      answeredWithDefaults = false
      if decoded.schema <= Settings.currentSchema { lastReadableSettings = decoded }
      lastSubmittedSettings = decoded
      return decoded
    }
    // "No file" says nothing in a folder that is gone. Asked before and after
    // the read: a volume that goes away, or comes back, in between must not
    // pass for a folder without a file.
    let folder = url.deletingLastPathComponent().path
    let wasThere = FileManager.default.fileExists(atPath: folder)
    guard let data = try? Data(contentsOf: url), let settings = try? JSONDecoder().decode(Settings.self, from: data)
    else {
      let fileIsThere = FileManager.default.fileExists(atPath: url.path)
      answeredWithDefaults = fileIsThere || !wasThere || !FileManager.default.fileExists(atPath: folder)
      lastSubmittedSettings = Settings()
      return Settings()
    }
    answeredWithDefaults = false
    if settings.schema <= Settings.currentSchema { lastReadableSettings = settings }
    lastSubmittedSettings = settings
    return settings
  }

  /// Where a settings file that could not be read is kept.
  public var unreadableURL: URL { url.deletingPathExtension().appendingPathExtension("unreadable.json") }

  public func save(_ settings: Settings) throws {
    if let pinnedDirectory {
      try savePinned(settings, pinnedDirectory: pinnedDirectory)
      answeredWithDefaults = false
      return
    }

    // A file that is there and cannot be read holds somebody's settings: a
    // hand edit gone wrong, or a newer version's format. ``load()`` answered
    // with the defaults, and writing them over the file would destroy the
    // rest without a trace. So the file is kept beside the new one, and
    // when it cannot be kept, nothing is written: the save fails instead.
    // Only a file that is not there is free to be made. One that is there
    // and cannot be read at all (no right to read it) is kept like one that
    // cannot be understood: writing over it would lose it just the same.
    //
    // Two more files are kept the same way although they can be read. One
    // comes from a newer version (a higher schema): it decodes, because
    // only known keys are read, and written back it would have lost what
    // the newer version added. The other is a file that could not be read
    // when the settings were loaded, or whose folder was gone then, and can be
    // read now: the settings in memory are the defaults then, not what the
    // file holds.
    var understood: Bool
    // Whether the file's bytes can be read at all, and whether a source exists to preserve.
    var readable = true
    var sourceExists = true
    do {
      let data = try Data(contentsOf: url)
      let onDisk = try? JSONDecoder().decode(Settings.self, from: data)
      understood = onDisk.map { $0.schema <= Settings.currentSchema } ?? false
      if answeredWithDefaults { understood = false }
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      understood = true
      sourceExists = false
    } catch {
      understood = false
      readable = false
    }
    if !understood, sourceExists {
      // An older kept file makes room. If it cannot, the copy below fails.
      try? FileManager.default.removeItem(at: unreadableURL)
      // A copy, so that the file stays in its place until the new one
      // replaces it: with the file moved away and the write failing, a
      // restart would find no settings at all. When the copy fails, nothing
      // is written. Only a file that cannot be read is moved: it cannot be
      // copied, and a restart would read nothing from it either way.
      if readable {
        try FileManager.default.copyItem(at: url, to: unreadableURL)
      } else {
        try FileManager.default.moveItem(at: url, to: unreadableURL)
      }
    }
    // Written as this version's own: with the schema of a newer file kept,
    // the next save would take this file for the newer version's again,
    // and put it in the place of the copy that holds what that version wrote.
    var written = settings
    written.schema = Settings.currentSchema
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    let bytes = try encoder.encode(written)
    guard bytes.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }
    try AtomicFile.write(bytes, to: url)
    // The file is this process's own from here on.
    answeredWithDefaults = false
  }

  private static func mergedValue<Value: Equatable>(base: Value, edit: Value, disk: Value) -> Value {
    edit != base ? edit : disk
  }

  private static func mergingApp(base: AppSettings, edit: AppSettings, disk: AppSettings) -> AppSettings {
    var merged = disk
    merged.name = mergedValue(base: base.name, edit: edit.name, disk: disk.name)
    merged.step = mergedValue(base: base.step, edit: edit.step, disk: disk.step)
    merged.keyOwner = mergedValue(base: base.keyOwner, edit: edit.keyOwner, disk: disk.keyOwner)
    merged.takeoverNoticeShown = mergedValue(base: base.takeoverNoticeShown, edit: edit.takeoverNoticeShown, disk: disk.takeoverNoticeShown)
    merged.selfZoomHintShown = mergedValue(base: base.selfZoomHintShown, edit: edit.selfZoomHintShown, disk: disk.selfZoomHintShown)
    return merged
  }

  /// Merges an edit made from one settings version with choices that appeared meanwhile.
  private static func merging(base: Settings, edit: Settings, disk: Settings) -> Settings {
    var merged = disk
    merged.schema = Settings.currentSchema
    merged.showHUD = mergedValue(base: base.showHUD, edit: edit.showHUD, disk: disk.showHUD)
    merged.showSelfZoomHint = mergedValue(base: base.showSelfZoomHint, edit: edit.showSelfZoomHint, disk: disk.showSelfZoomHint)
    merged.pointerSpeedCompensation = mergedValue(
      base: base.pointerSpeedCompensation, edit: edit.pointerSpeedCompensation, disk: disk.pointerSpeedCompensation)
    merged.setupCompleted = mergedValue(base: base.setupCompleted, edit: edit.setupCompleted, disk: disk.setupCompleted)
    var apps: [String: AppSettings] = [:]
    for bundleID in Set(base.apps.keys).union(edit.apps.keys).union(disk.apps.keys) {
      let baseApp = base.apps[bundleID]
      let editApp = edit.apps[bundleID]
      let diskApp = disk.apps[bundleID]
      // An untouched app follows the intervening file, including its deletion.
      if editApp == baseApp {
        apps[bundleID] = diskApp
        continue
      }
      // A reset to defaults is explicit user intent for that app.
      guard let editApp else { continue }
      if let baseApp {
        // An intervening reset deleted the disk entry. Only fields the edit
        // itself changed survive; the stale snapshot is not copied wholesale.
        apps[bundleID] = mergingApp(base: baseApp, edit: editApp, disk: diskApp ?? AppSettings(name: editApp.name))
      } else if let diskApp {
        // Both sides learned the app independently. The edit's preference
        // changes are measured from the defaults, while the disk keeps fields
        // the edit never touched. The current name is metadata, not a choice.
        var merged = mergingApp(base: AppSettings(name: editApp.name), edit: editApp, disk: diskApp)
        merged.name = editApp.name
        apps[bundleID] = merged.isDefault ? nil : merged
      } else {
        apps[bundleID] = editApp
      }
    }
    merged.apps = apps
    return merged
  }

  /// Saves through the one directory descriptor whose lock this process owns.
  ///
  /// Inspection, preservation and replacement have to stay in that one
  /// directory: a replacement that takes the public path between them would
  /// otherwise be written on the strength of another directory's contents.
  private func savePinned(_ settings: Settings, pinnedDirectory: PinnedStateDirectory) throws {
    var requested = settings
    requested.schema = Settings.currentSchema
    var writtenSettings: Settings?
    try pinnedDirectory.withUsableFileDescriptor { directory in
      let onDiskBytes: Data?
      var readable = true
      do {
        do {
          onDiskBytes = try AtomicFile.dataIfPresent(named: url.lastPathComponent, inDirectory: directory)
        } catch let error as POSIXError where error.code == .EFBIG {
          // Affected versions could leave valid settings beyond the normal
          // input ceiling. Inspect them with the same recovery bound as load.
          onDiskBytes = try AtomicFile.recoveryDataIfPresent(named: url.lastPathComponent, inDirectory: directory)
        }
      } catch {
        onDiskBytes = nil
        readable = false
      }
      afterPinnedInspection?()

      var understood = false
      var sourceExists = true
      var onDiskSettings: Settings?
      var foreignEditCapturedInPreservation: Settings?
      if readable {
        if let onDiskBytes {
          onDiskSettings = try? JSONDecoder().decode(Settings.self, from: onDiskBytes)
          understood = onDiskSettings.map { $0.schema <= Settings.currentSchema } ?? false
        } else {
          understood = true
          sourceExists = false
        }
      }
      var settingsToWrite = requested
      if let onDiskSettings, onDiskSettings.schema <= Settings.currentSchema {
        // The file itself is the safest base when this store never read one.
        settingsToWrite = Self.merging(base: lastSubmittedSettings ?? lastReadableSettings ?? onDiskSettings, edit: requested, disk: onDiskSettings)
      } else if !sourceExists, let base = lastSubmittedSettings ?? lastReadableSettings {
        // Removing the file is an intervening reset. Measure this edit from
        // the caller's snapshot, but merge it into defaults rather than
        // recreating every stale preference that snapshot happened to hold.
        settingsToWrite = Self.merging(base: base, edit: requested, disk: Settings())
      }
      let encoder = JSONEncoder()
      encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
      let bytes = try encoder.encode(settingsToWrite)
      // Settings too large for this reader must never replace readable ones.
      guard bytes.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }

      // A missing source means preservation already finished (or there was never
      // anything to preserve). Repeating it would delete the only backup.
      if !understood, sourceExists {
        if readable, let onDiskBytes {
          // Atomic replacement keeps the older backup when staging this one fails.
          if let writeUnreadablePreservation {
            try writeUnreadablePreservation(onDiskBytes, unreadableURL.lastPathComponent, directory)
          } else {
            try AtomicFile.write(
              onDiskBytes, named: unreadableURL.lastPathComponent, inDirectory: directory,
              ownershipIsCurrent: pinnedDirectory.namesSafePublicDirectory)
          }
        } else {
          // The preserved copy of an earlier failure is evidence too: the
          // preferred name is taken only exclusively, never by replacement.
          var preserved = false
          var capturedName: String?
          let unique = "\(unreadableURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
          for backupName in [unreadableURL.lastPathComponent, unique] {
            if renameatx_np(directory, url.lastPathComponent, directory, backupName, UInt32(RENAME_EXCL)) == 0 {
              preserved = true
              capturedName = backupName
              break
            }
            if errno != EEXIST { break }
          }
          if !preserved { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
          // Whatever the rename captured is read back from its new name — a
          // race-free read, because the name is exclusively this write's now.
          // A backup tool that restored valid settings between the failed read
          // and the rename did not write unreadable debris: those preferences
          // are disk truth and join the write like any foreign edit.
          if let capturedName,
            let capturedBytes = try? AtomicFile.recoveryDataIfPresent(named: capturedName, inDirectory: directory),
            let restored = try? JSONDecoder().decode(Settings.self, from: capturedBytes),
            restored.schema <= Settings.currentSchema, restored != Settings()
          {
            foreignEditCapturedInPreservation = restored
          }
        }
      }

      beforePinnedSaveWrite?()
      var foreignEdit: Settings?
      // The swap finding no target after inspection read one means the file
      // was deleted inside this write — a reset the save must not resurrect.
      var targetDisappeared = false
      try AtomicFile.writeCapturingDisplaced(
        bytes, named: url.lastPathComponent, inDirectory: directory,
        ownershipIsCurrent: pinnedDirectory.namesSafePublicDirectory,
        onExclusiveCreate: { targetDisappeared = true }
      ) { displacedName in
        let captured = try? AtomicFile.recoveryDataIfPresent(named: displacedName, inDirectory: directory)
        // The file seen during inspection is already accounted for. Anything
        // else was swapped in meanwhile and is not part of what this write knows.
        if let captured, captured == onDiskBytes { return false }
        // A readable settings file that arrived during this very write holds
        // an edit this write never saw. Rather than dropping it into a backup
        // and answering success, its fields are merged into what is written —
        // a shortcut restored from backup survives a level saved beside it.
        if let captured,
          let foreign = try? JSONDecoder().decode(Settings.self, from: captured),
          foreign.schema <= Settings.currentSchema, foreign != onDiskSettings
        {
          // The edit is merged below — but the merge write can still fail, and
          // then these bytes are the only copy left. They are kept beside the
          // record like any evidence this hand must not destroy.
          foreignEdit = foreign
        }
        let preferred = unreadableURL.lastPathComponent
        let unique = "\(unreadableURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
        for backupName in [preferred, unique] {
          if renameatx_np(directory, displacedName, directory, backupName, UInt32(RENAME_EXCL)) == 0 {
            fsync(directory)
            return true
          }
          if errno != EEXIST { break }
        }
        // Better a hidden leftover than destruction of evidence that cannot be moved.
        return true
      }
      // A deletion inside the write is an intervening reset to defaults. The
      // caller's edit is measured against what it saw and applied onto those
      // defaults, so the reset stands where the edit never spoke.
      if targetDisappeared, let base = onDiskSettings, foreignEdit == nil {
        let merged = Self.merging(base: base, edit: settingsToWrite, disk: Settings())
        if merged != settingsToWrite {
          let mergedBytes = try encoder.encode(merged)
          guard mergedBytes.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }
          var foreignEscapedResetMerge = false
          try AtomicFile.writeCapturingDisplaced(
            mergedBytes, named: url.lastPathComponent, inDirectory: directory,
            ownershipIsCurrent: pinnedDirectory.namesSafePublicDirectory
          ) { displacedAgain in
            let displacedBytes = try? AtomicFile.recoveryDataIfPresent(named: displacedAgain, inDirectory: directory)
            if let displacedBytes, displacedBytes == bytes { return false }
            // A readable edit recreated inside this write is preserved below,
            // but nothing merged it — the save must not answer success over it.
            if let displacedBytes,
              let foreign = try? JSONDecoder().decode(Settings.self, from: displacedBytes),
              foreign.schema <= Settings.currentSchema
            {
              foreignEscapedResetMerge = true
            }
            let preferred = unreadableURL.lastPathComponent
            let unique = "\(unreadableURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
            for backupName in [preferred, unique] {
              if renameatx_np(directory, displacedAgain, directory, backupName, UInt32(RENAME_EXCL)) == 0 {
                fsync(directory)
                return true
              }
              if errno != EEXIST { break }
            }
            return true
          }
          if foreignEscapedResetMerge { throw POSIXError(.EBUSY) }
          settingsToWrite = merged
        }
      }
      if foreignEdit == nil { foreignEdit = foreignEditCapturedInPreservation }
      // An edit that arrived during the write is merged over what was just
      // committed and written once more: what the caller intended still wins
      // where both changed a field, and the foreign change is never dropped.
      if let foreignEdit {
        let merged = Self.merging(base: onDiskSettings ?? Settings(), edit: settingsToWrite, disk: foreignEdit)
        if merged != settingsToWrite {
          let mergedBytes = try encoder.encode(merged)
          guard mergedBytes.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }
          var foreignEscapedMerge = false
          var mergeTargetDisappeared = false
          beforeMergeWrite?()
          try AtomicFile.writeCapturingDisplaced(
            mergedBytes, named: url.lastPathComponent, inDirectory: directory,
            ownershipIsCurrent: pinnedDirectory.namesSafePublicDirectory,
            onExclusiveCreate: { mergeTargetDisappeared = true }
          ) { displacedAgain in
            let displacedBytes = try? AtomicFile.recoveryDataIfPresent(named: displacedAgain, inDirectory: directory)
            // What this write displaces should be exactly the first write —
            // already accounted for. Anything else is a version that arrived
            // in the gap and is never deleted unseen.
            if let displacedBytes, displacedBytes == bytes { return false }
            if let displacedBytes,
              let foreign = try? JSONDecoder().decode(Settings.self, from: displacedBytes),
              foreign.schema <= Settings.currentSchema
            {
              foreignEscapedMerge = true
            }
            let unique = "\(unreadableURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
            for backupName in [unreadableURL.lastPathComponent, unique] {
              if renameatx_np(directory, displacedAgain, directory, backupName, UInt32(RENAME_EXCL)) == 0 {
                fsync(directory)
                return true
              }
              if errno != EEXIST { break }
            }
            return true
          }
          // A further foreign version arrived between the two swaps: it is
          // preserved beside the record, but nothing merged it — the save
          // cannot answer success over preferences it left behind.
          if foreignEscapedMerge { throw POSIXError(.EBUSY) }
          if mergeTargetDisappeared {
            // The file deleted inside this merge is an intervening reset. What
            // was just written still holds preferences the reset erased, so it
            // is written once more — the edit onto defaults, nothing else.
            let ontoDefaults = Self.merging(base: onDiskSettings ?? Settings(), edit: settingsToWrite, disk: Settings())
            let resetBytes = try encoder.encode(ontoDefaults)
            guard resetBytes.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }
            var escapedAgain = false
            try AtomicFile.writeCapturingDisplaced(
              resetBytes, named: url.lastPathComponent, inDirectory: directory,
              ownershipIsCurrent: pinnedDirectory.namesSafePublicDirectory
            ) { displacedOnceMore in
              let displacedBytes = try? AtomicFile.recoveryDataIfPresent(named: displacedOnceMore, inDirectory: directory)
              if let displacedBytes, displacedBytes == mergedBytes { return false }
              if let displacedBytes,
                let foreign = try? JSONDecoder().decode(Settings.self, from: displacedBytes),
                foreign.schema <= Settings.currentSchema
              {
                escapedAgain = true
              }
              let unique = "\(unreadableURL.deletingPathExtension().lastPathComponent)-\(UUID().uuidString).json"
              for backupName in [unreadableURL.lastPathComponent, unique] {
                if renameatx_np(directory, displacedOnceMore, directory, backupName, UInt32(RENAME_EXCL)) == 0 {
                  fsync(directory)
                  return true
                }
                if errno != EEXIST { break }
              }
              return true
            }
            if escapedAgain { throw POSIXError(.EBUSY) }
            settingsToWrite = ontoDefaults
          } else {
            settingsToWrite = merged
          }
        }
      }
      writtenSettings = settingsToWrite
    }
    if let writtenSettings {
      lastReadableSettings = writtenSettings
      lastSubmittedSettings = requested
    }
  }

}
