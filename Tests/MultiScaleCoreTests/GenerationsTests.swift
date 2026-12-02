import Testing

@testable import MultiScaleCore

@Suite("Generations of answers out of order")
struct GenerationsTests {
  @Test("An answer to an older ask can never overwrite a newer one")
  func anOlderAnswerCannotOverwrite() {
    // Arrange: the same question is asked twice — the first ask is slow,
    // the second fast, so the first answer lands last.
    var generations = Generations<Int32>()
    let slow = generations.start(100)
    let fast = generations.start(100)

    // Act + Assert: the fast answer is written; the slow one, landing after, is stale.
    #expect(generations.isCurrent(100, token: fast))
    #expect(!generations.isCurrent(100, token: slow))
  }

  @Test("Different keys have generations of their own")
  func keysAreIndependent() {
    // Arrange
    var generations = Generations<Int32>()
    let firstOfOne = generations.start(100)
    _ = generations.start(200)

    // Act + Assert: another key's ask does not stale this one's.
    #expect(generations.isCurrent(100, token: firstOfOne))
  }

  @Test("A question never asked has no current answer")
  func anUnaskedQuestionHasNoAnswer() {
    // Arrange
    let generations = Generations<Int32>()

    // Act + Assert
    #expect(!generations.isCurrent(100, token: 1))
  }
}
