import Foundation

/// The gallery: draws every surface to PNG files. Developer command.
enum Gallery {
  static func run(directory: String) -> Never {
    FileHandle.standardError.write(Data("multi-scale: the gallery is not built yet\n".utf8))
    exit(1)
  }
}
