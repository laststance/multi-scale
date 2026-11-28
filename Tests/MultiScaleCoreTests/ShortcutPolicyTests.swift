import Testing

@testable import MultiScaleCore

/// An app in front whose menus were read completely and have no zoom keys.
private func context(
  menus: MenuReading = MenuReading(zoomKeys: .free, resetKey: .free), owner: KeyOwner = .automatic, zoomed: Bool = false,
  anythingZoomed: Bool = false, hasApp: Bool = true
) -> ShortcutContext {
  ShortcutContext(hasFrontmostApp: hasApp, menus: menus, owner: owner, frontmostIsZoomed: zoomed, anythingZoomed: anythingZoomed)
}

@Suite("Who gets Command-plus")
struct ShortcutPolicyTests {
  @Test("Command-plus zooms in an app whose menus have no item for it")
  func plainKeyIsTakenWhenTheAppHasNone() {
    // Arrange
    let key = KeyStroke(character: "+", command: true)

    // Act
    let decision = ShortcutPolicy.decide(key, context: context())

    // Assert
    #expect(decision == .take(.zoomIn))
  }

  @Test("The keys are matched by the character produced, so plus, equals and minus work on US and JIS keyboards")
  func keysAreMatchedByCharacter() {
    // Arrange: "+" is Shift-= on a US keyboard and Shift-; on a JIS keyboard.
    let plus = KeyStroke(character: "+", command: true)
    let equals = KeyStroke(character: "=", command: true)
    let minus = KeyStroke(character: "-", command: true)

    // Act
    let decisions = [plus, equals, minus].map { ShortcutPolicy.decide($0, context: context()) }

    // Assert
    #expect(decisions == [.take(.zoomIn), .take(.zoomIn), .take(.zoomOut)])
  }

  @Test("An app with its own Command-plus keeps the key, and the hint is offered for zoom in only")
  func anAppThatZoomsItselfKeepsItsKeys() {
    // Arrange
    let owning = context(menus: MenuReading(zoomKeys: .owns, resetKey: .owns))

    // Act
    let plus = ShortcutPolicy.decide(KeyStroke(character: "+", command: true), context: owning)
    let minus = ShortcutPolicy.decide(KeyStroke(character: "-", command: true), context: owning)
    let zero = ShortcutPolicy.decide(KeyStroke(character: "0", command: true), context: owning)

    // Assert
    #expect(plus == .passWithHint)
    #expect(minus == .pass)
    #expect(zero == .pass)
  }

  @Test("Until an app's menus were read, or when reading them failed, Command-plus goes to the app")
  func anUnknownReadingNeverTakesAKey() {
    // Arrange
    let unread = context(menus: .unknown)

    // Act
    let decision = ShortcutPolicy.decide(KeyStroke(character: "+", command: true), context: unread)

    // Assert
    #expect(decision == .pass)
  }

  @Test("The user's choice for an app overrides what its menus say, in both directions")
  func theUsersChoiceWins() {
    // Arrange
    let takeFromOwner = context(menus: MenuReading(zoomKeys: .owns, resetKey: .free), owner: .tool)
    let leaveToApp = context(owner: .app)
    let key = KeyStroke(character: "+", command: true)

    // Act
    let taken = ShortcutPolicy.decide(key, context: takeFromOwner)
    let left = ShortcutPolicy.decide(key, context: leaveToApp)

    // Assert
    #expect(taken == .take(.zoomIn))
    #expect(left == .pass)
  }

  @Test("Command-0 resets only while the app is zoomed and has no Command-0 item of its own")
  func plainResetNeedsAZoomedAppWithoutItsOwnItem() {
    // Arrange
    let key = KeyStroke(character: "0", command: true)

    // Act
    let zoomed = ShortcutPolicy.decide(key, context: context(zoomed: true))
    let notZoomed = ShortcutPolicy.decide(key, context: context(zoomed: false))
    let appHasItem = ShortcutPolicy.decide(key, context: context(menus: MenuReading(zoomKeys: .free, resetKey: .owns), zoomed: true))

    // Assert
    #expect(zoomed == .take(.reset))
    #expect(notZoomed == .pass)
    #expect(appHasItem == .pass)
  }

  @Test("Control-Command-plus zooms every app, also one that has its own Command-plus")
  func theControlSetAlwaysZooms() {
    // Arrange
    let owning = context(menus: MenuReading(zoomKeys: .owns, resetKey: .owns))

    // Act
    let zoomIn = ShortcutPolicy.decide(KeyStroke(character: "+", command: true, control: true), context: owning)
    let zoomOut = ShortcutPolicy.decide(KeyStroke(character: "-", command: true, control: true), context: owning)

    // Assert
    #expect(zoomIn == .take(.zoomIn))
    #expect(zoomOut == .take(.zoomOut))
  }

  @Test("Control-Command-0 reaches Finder's Use Stacks unless the app in front is zoomed")
  func controlResetIsTakenOnlyWhenThereIsSomethingToReset() {
    // Arrange
    let key = KeyStroke(character: "0", command: true, control: true)

    // Act
    let notZoomed = ShortcutPolicy.decide(key, context: context(zoomed: false))
    let zoomed = ShortcutPolicy.decide(key, context: context(zoomed: true))

    // Assert
    #expect(notZoomed == .pass)
    #expect(zoomed == .take(.reset))
  }

  @Test("Control-Option-Command-0 restores everything only while something is zoomed")
  func thePanicShortcutIsTakenOnlyWhenSomethingIsZoomed() {
    // Arrange
    let key = KeyStroke(character: "0", command: true, control: true, option: true)

    // Act
    let nothingZoomed = ShortcutPolicy.decide(key, context: context(anythingZoomed: false))
    let somethingZoomed = ShortcutPolicy.decide(key, context: context(anythingZoomed: true, hasApp: false))

    // Assert
    #expect(nothingZoomed == .pass)
    #expect(somethingZoomed == .take(.restoreAll))
  }

  @Test("A key without Command, or with Option, is never the tool's")
  func otherChordsPass() {
    // Arrange
    let typed = KeyStroke(character: "+", command: false)
    let optionChord = KeyStroke(character: "+", command: true, option: true)
    let otherKey = KeyStroke(character: "a", command: true)

    // Act
    let decisions = [typed, optionChord, otherKey].map { ShortcutPolicy.decide($0, context: context()) }

    // Assert
    #expect(decisions == [.pass, .pass, .pass])
  }

  @Test("A key that repeats because it is held is kept from the app without zooming again")
  func aRepeatIsSwallowed() {
    // Arrange
    let held = KeyStroke(character: "+", command: true, isRepeat: true)

    // Act
    let decision = ShortcutPolicy.decide(held, context: context())

    // Assert
    #expect(decision == .swallow)
  }

  @Test("With no app in front, the zoom keys are left alone")
  func noFrontmostAppMeansNoZoom() {
    // Arrange
    let key = KeyStroke(character: "+", command: true, control: true)

    // Act
    let decision = ShortcutPolicy.decide(key, context: context(hasApp: false))

    // Assert
    #expect(decision == .pass)
  }
}

@Suite("Reading an app's menus")
struct MenuReadingTests {
  @Test("A complete reading with no zoom items says the keys are free")
  func aCompleteEmptyReadingIsFree() {
    // Arrange
    let items = [MenuItemKey(character: "c"), MenuItemKey(character: "v")]

    // Act
    let reading = MenuReading.classify(items, complete: true)

    // Assert
    #expect(reading == MenuReading(zoomKeys: .free, resetKey: .free))
  }

  @Test("A reading that failed part-way does not say the keys are free")
  func anIncompleteReadingIsUnknown() {
    // Arrange
    let items = [MenuItemKey(character: "c")]

    // Act
    let reading = MenuReading.classify(items, complete: false)

    // Assert
    #expect(reading == MenuReading(zoomKeys: .unknown, resetKey: .unknown))
  }

  @Test("Terminal's Bigger, Smaller and Default Font Size make it the owner of all three keys")
  func terminalOwnsItsKeys() {
    // Arrange
    let items = [MenuItemKey(character: "0"), MenuItemKey(character: "+"), MenuItemKey(character: "-")]

    // Act
    let reading = MenuReading.classify(items, complete: true)

    // Assert
    #expect(reading == MenuReading(zoomKeys: .owns, resetKey: .owns))
  }

  @Test("Finder's Control-Command-0 is not a Command-0 item")
  func chordsWithControlDoNotCount() {
    // Arrange
    let items = [MenuItemKey(character: "0", control: true), MenuItemKey(character: "0", control: true, option: true)]

    // Act
    let reading = MenuReading.classify(items, complete: true)

    // Assert
    #expect(reading == MenuReading(zoomKeys: .free, resetKey: .free))
  }

  @Test("An item that was seen counts even when the rest of the reading failed")
  func aSeenItemIsCertain() {
    // Arrange
    let items = [MenuItemKey(character: "+")]

    // Act
    let reading = MenuReading.classify(items, complete: false)

    // Assert
    #expect(reading == MenuReading(zoomKeys: .owns, resetKey: .unknown))
  }
}
