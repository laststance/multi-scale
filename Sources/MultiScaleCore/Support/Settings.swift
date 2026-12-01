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

  /// - Parameters:
  ///   - url: The settings file, normally ``PathLayout/settingsURL``.
  ///   - pinnedDirectory: The directory whose agent lock this process holds, when it holds one.
  public init(url: URL, pinnedDirectory: PinnedStateDirectory? = nil) {
    self.url = url
    self.pinnedDirectory = pinnedDirectory
  }

  /// Whether ``load()`` answered with the defaults although a file is there.
  /// What that file holds is then not in the settings a save would write.
  private var answeredWithDefaults = false

  public func load() -> Settings {
    if let pinnedDirectory {
      var fileIsThere = false
      var decoded: Settings?
      do {
        if let data = try pinnedDirectory.withUsableFileDescriptor({ directory in
          try AtomicFile.dataIfPresent(named: url.lastPathComponent, inDirectory: directory)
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
        return Settings()
      }
      answeredWithDefaults = false
      return decoded
    }
    guard let data = try? Data(contentsOf: url), let settings = try? JSONDecoder().decode(Settings.self, from: data)
    else {
      answeredWithDefaults = FileManager.default.fileExists(atPath: url.path)
      return Settings()
    }
    answeredWithDefaults = false
    return settings
  }

  /// Where a settings file that could not be read is kept.
  public var unreadableURL: URL { url.deletingPathExtension().appendingPathExtension("unreadable.json") }

  public func save(_ settings: Settings) throws {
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
    // when the settings were loaded and can be read now: the settings in
    // memory are the defaults then, not what the file holds.
    var understood: Bool
    // Whether the file's bytes can be read at all.
    var readable = true
    var onDiskBytes: Data?
    if let pinnedDirectory {
      do {
        if let data = try pinnedDirectory.withUsableFileDescriptor({ directory in
          try AtomicFile.dataIfPresent(named: url.lastPathComponent, inDirectory: directory)
        }) {
          onDiskBytes = data
          let onDisk = try? JSONDecoder().decode(Settings.self, from: data)
          understood = onDisk.map { $0.schema <= Settings.currentSchema } ?? false
          if answeredWithDefaults { understood = false }
        } else {
          understood = true
        }
      } catch {
        understood = false
        readable = false
      }
    } else {
      do {
        let data = try Data(contentsOf: url)
        onDiskBytes = data
        let onDisk = try? JSONDecoder().decode(Settings.self, from: data)
        understood = onDisk.map { $0.schema <= Settings.currentSchema } ?? false
        if answeredWithDefaults { understood = false }
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        understood = true
      } catch {
        understood = false
        readable = false
      }
    }
    if !understood {
      // An older kept file makes room. If it cannot, the copy below fails.
      if let pinnedDirectory {
        _ = try? pinnedDirectory.withUsableFileDescriptor { directory in
          unlinkat(directory, unreadableURL.lastPathComponent, 0)
        }
      } else {
        try? FileManager.default.removeItem(at: unreadableURL)
      }
      // A copy, so that the file stays in its place until the new one
      // replaces it: with the file moved away and the write failing, a
      // restart would find no settings at all. When the copy fails, nothing
      // is written. Only a file that cannot be read is moved: it cannot be
      // copied, and a restart would read nothing from it either way.
      if let pinnedDirectory {
        try pinnedDirectory.withUsableFileDescriptor { directory in
          if readable, let onDiskBytes {
            try AtomicFile.write(
              onDiskBytes, named: unreadableURL.lastPathComponent, inDirectory: directory,
              ownershipIsCurrent: pinnedDirectory.namesPublicDirectory)
          } else if renameat(directory, url.lastPathComponent, directory, unreadableURL.lastPathComponent) != 0 {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          }
        }
      } else if readable {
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
    if let pinnedDirectory {
      try pinnedDirectory.withUsableFileDescriptor { directory in
        try AtomicFile.write(
          try encoder.encode(written), named: url.lastPathComponent, inDirectory: directory,
          ownershipIsCurrent: pinnedDirectory.namesPublicDirectory)
      }
    } else {
      try AtomicFile.write(try encoder.encode(written), to: url)
    }
    // The file is this process's own from here on.
    answeredWithDefaults = false
  }
}
