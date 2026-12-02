import Foundation
import Testing

// What the property tests have in common: how many random sequences they try, a random source that means the same
// on every Swift release, and the one failure message that lets a person replay a sequence. The tests themselves
// are in `*PropertyTests.swift`; the invariants they bind are written in docs/invariants.md.

/// How many random sequences each property test tries, and from which seed.
///
/// The same tests do three jobs, and the environment tells them which. A short run comes with every `make test` and
/// every pull request. A long run comes every night (`.github/workflows/nightly-properties.yml`), split into ranges of
/// seeds. And one sequence is replayed when a run found a failure.
///
/// - `FUZZ_RUNS`: the number of sequences each property tries. A whole number above zero.
/// - `FUZZ_SEED`: the seed of the first sequence; the others follow in order. A whole number, 1 when not set, so that
///   a run with nothing set is the same run everywhere.
///
/// A malformed value is a failure of the test that reads it, not a silent default: a typo in a nightly job would
/// otherwise turn a million sequences into a few thousand and say nothing.
enum PropertyKnobs {
  /// Sequences per property when `FUZZ_RUNS` is not set. Chosen so that all property tests together add at most about
  /// five seconds to `make test`, also when they run one after another (measured in docs/invariants.md).
  static let defaultRuns = 3000
  /// The seed of the first sequence when `FUZZ_SEED` is not set.
  static let defaultFirstSeed: UInt64 = 1

  /// The seeds this run tries, in order.
  static var seeds: Range<UInt64> {
    let first = number(named: "FUZZ_SEED", allowZero: true) ?? defaultFirstSeed
    let runs = number(named: "FUZZ_RUNS", allowZero: false) ?? UInt64(defaultRuns)
    // A half-open range cannot represent a request that reaches UInt64.max.
    // Say so as a test failure rather than passing after zero or fewer sequences.
    let end = first.addingReportingOverflow(runs)
    if end.overflow {
      Issue.record("FUZZ_SEED \(first) with FUZZ_RUNS \(runs) exceeds the representable seed range")
      return first..<first
    }
    return first..<end.partialValue
  }

  /// A whole number from the environment, or `nil` when the variable is not set.
  private static func number(named name: String, allowZero: Bool) -> UInt64? {
    guard let text = ProcessInfo.processInfo.environment[name] else { return nil }
    guard let value = UInt64(text), allowZero || value > 0 else {
      Issue.record("\(name) is '\(text)': it has to be a whole number\(allowZero ? "" : " above zero"). The default is used instead.")
      return nil
    }
    return value
  }
}

/// A random source that gives a seed the same sequence on every Swift release.
///
/// The standard library's `Int.random(in:using:)` and `Bool.random(using:)` turn bits into numbers in a way that no
/// release promises to keep. A seed named by a failure on a CI runner would then play another sequence on the
/// reader's Mac. Here every pick is plain arithmetic on the output of SplitMix64.
struct SequenceRandom: RandomNumberGenerator {
  private var state: UInt64

  /// - Parameters:
  ///   - seed: The number a failure names.
  ///   - property: The name of the property. Two properties given one seed draw different sequences from it, so that
  ///     a seed that finds nothing in one is not the same sequence in the next.
  init(seed: UInt64, property: String) {
    state = (seed &* 0x9E37_79B9_7F4A_7C15) ^ Self.fingerprint(of: property)
  }

  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var mixed = state
    mixed = (mixed ^ (mixed >> 30)) &* 0xBF58_476D_1CE4_E5B9
    mixed = (mixed ^ (mixed >> 27)) &* 0x94D0_49BB_1331_11EB
    return mixed ^ (mixed >> 31)
  }

  /// A whole number from 0 up to, not including, `bound`.
  mutating func below(_ bound: Int) -> Int { Int(next() % UInt64(bound)) }

  /// A whole number from `low` to `high`, both included.
  mutating func between(_ low: Int, _ high: Int) -> Int { low + below(high - low + 1) }

  /// `true` or `false`, each as often as the other.
  mutating func coin() -> Bool { below(2) == 0 }

  /// `true` once in `times` on average.
  mutating func oneIn(_ times: Int) -> Bool { below(times) == 0 }

  /// One of the options, each as often as the others.
  mutating func pick<Element>(_ options: [Element]) -> Element { options[below(options.count)] }

  /// A number that is the same for a name in every process (the standard library's hash is not).
  private static func fingerprint(of name: String) -> UInt64 {
    var hash: UInt64 = 0xCBF2_9CE4_8422_2325
    for byte in name.utf8 { hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01B3 }
    return hash
  }
}

/// The sequences that broke an invariant, with what a person needs to replay each.
///
/// A property test adds to it whenever a sequence breaks the invariant, stops at ``limit`` (a broken invariant breaks in
/// thousands of sequences, and the first few say as much as all of them), and ends with one expectation whose message
/// is the one of ``expectNone(invariant:filter:sourceLocation:)``.
struct PropertyViolations {
  struct Violation {
    let seed: UInt64
    /// What was wrong, with the values.
    let what: String
    /// Everything the sequence did, in order, in words.
    let events: [String]
  }

  /// How many sequences are collected before a run stops.
  let limit = 3
  private(set) var found: [Violation] = []
  /// The seeds the run went through, to say how far it got.
  private(set) var tried = 0

  var isEmpty: Bool { found.isEmpty }
  var isFull: Bool { found.count >= limit }

  /// Counts a sequence that was played to its end, broken or not.
  mutating func played() { tried += 1 }

  mutating func add(seed: UInt64, what: String, events: [String]) {
    found.append(Violation(seed: seed, what: what, events: events))
  }

  /// Fails the test, once, when a sequence broke the invariant, with the message of ``message(invariant:filter:)``.
  ///
  /// It records the failure itself instead of passing `isEmpty` to `#expect`: the expectation would print the whole
  /// collection a second time under the message.
  ///
  /// - Parameters:
  ///   - invariant: The invariant in a sentence, as docs/invariants.md says it.
  ///   - filter: What `swift test --filter` takes to run this test alone.
  func expectNone(invariant: String, filter: String, sourceLocation: SourceLocation = #_sourceLocation) {
    guard !isEmpty else { return }
    Issue.record(Comment(rawValue: message(invariant: invariant, filter: filter)), sourceLocation: sourceLocation)
  }

  /// The failure to show: the invariant, each broken sequence with its seed and events, and how to replay it.
  ///
  /// - Parameters:
  ///   - invariant: The invariant in a sentence, as docs/invariants.md says it.
  ///   - filter: What `swift test --filter` takes to run this test alone.
  func message(invariant: String, filter: String) -> String {
    var lines = ["\(invariant)", "It broke in \(found.count) of the \(tried) sequences played (the run stops at \(limit))."]
    for violation in found {
      lines.append("seed \(violation.seed): \(violation.what)")
      lines.append("  events: \(violation.events.joined(separator: ", "))")
      lines.append("  replay: SWIFT_DETERMINISTIC_HASHING=1 FUZZ_SEED=\(violation.seed) FUZZ_RUNS=1 make test")
      lines.append(
        "  or only this test: SWIFT_DETERMINISTIC_HASHING=1 FUZZ_SEED=\(violation.seed) FUZZ_RUNS=1 swift test $(scripts/test-flags.sh) --filter '\(filter)'")
    }
    return lines.joined(separator: "\n")
  }
}
