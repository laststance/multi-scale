import Foundation

/// The name of one `multi-scale restore`, which tells the result file of the
/// run it starts from every other.
///
/// Each invocation has a name that no other had. A process number would not
/// do: the file of an earlier command with the same number can be there, and
/// in a folder that takes no change it cannot be removed. Once the folder takes
/// changes again the run writes its answer to that very path, and the command
/// could not tell the old answer from the new one.
///
/// Made by the command, passed to the run it starts (`restore-only <name>`),
/// and part of the file names both use (``PathLayout/restoreResultURL(askedBy:)``).
public struct RestoreAsker: Hashable, Sendable {
  /// Letters, digits and hyphens only: it becomes part of a file name.
  public let name: String

  /// A name that no other invocation has.
  public init() {
    name = UUID().uuidString
  }

  /// The name a run was given, or `nil` for a word that is none.
  public init?(_ word: String) {
    let allowed = word.utf8.allSatisfy { byte in
      (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte)
        || (UInt8(ascii: "a")...UInt8(ascii: "z")).contains(byte) || byte == UInt8(ascii: "-")
    }
    guard allowed, !word.isEmpty, word.utf8.count <= 64, !word.hasPrefix("-") else { return nil }
    name = word
  }
}
