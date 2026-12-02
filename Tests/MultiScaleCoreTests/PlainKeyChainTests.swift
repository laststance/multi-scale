import Testing
@testable import MultiScaleCore

// Whether a chain of folded presses is a plain zoom-in, as unit tests
// (issue #16): a burst must keep the fact through folding, and one app's
// chain must never answer for another's.
@Suite("The plain-key chain")
struct PlainKeyChainTests {
  @Test("A burst of plain zoom-ins that folds into one step keeps the fact")
  func aBurstOfPlainZoomInsThatFoldsIntoOneStepKeepsTheFact() {
    // Arrange: three rapid plain Command-plus presses for one app.
    var chain = PlainKeyChain()
    chain.begin(for: 100, plainKey: true, action: .zoomIn)

    // Act: the second and third fold into the running step.
    chain.fold(for: 100, plainKey: true, action: .zoomIn)
    chain.fold(for: 100, plainKey: true, action: .zoomIn)

    // Assert: the step that ends carries the chain's plainness, though its
    // merged action is a percentage and no longer reads "zoom in".
    #expect(chain.end(for: 100) == true)
  }

  @Test("A chain with one press that is not a plain zoom-in is not plain")
  func aChainWithOnePressThatIsNotAPlainZoomInIsNotPlain() {
    // Arrange
    var chain = PlainKeyChain()
    chain.begin(for: 100, plainKey: true, action: .zoomIn)

    // Act: a Control-Command press joins the burst.
    chain.fold(for: 100, plainKey: false, action: .zoomIn)

    // Assert
    #expect(chain.end(for: 100) == false)
  }

  @Test("A reply for one app never consumes the fact of another")
  func aReplyForOneAppNeverConsumesTheFactOfAnother() {
    // Arrange: a plain chain in Safari, a taken-key chain in Notes, interleaved.
    var chain = PlainKeyChain()
    chain.begin(for: 100, plainKey: true, action: .zoomIn)
    chain.begin(for: 200, plainKey: false, action: .zoomIn)
    chain.fold(for: 100, plainKey: true, action: .zoomIn)

    // Act: Notes' step ends first.
    let notes = chain.end(for: 200)

    // Assert: Safari's fact is untouched by the reply that came in between.
    #expect(notes == false)
    #expect(chain.end(for: 100) == true)
  }

  @Test("A lone plain zoom-in press is a plain chain of one")
  func aLonePlainZoomInPressIsAPlainChainOfOne() {
    // Arrange + Act
    var chain = PlainKeyChain()
    chain.begin(for: 100, plainKey: true, action: .zoomIn)

    // Assert
    #expect(chain.end(for: 100) == true)
  }

  @Test("An app with no chain answers not plain")
  func anAppWithNoChainAnswersNotPlain() {
    // Arrange + Act + Assert
    var chain = PlainKeyChain()
    #expect(chain.end(for: 100) == false)
  }
}
