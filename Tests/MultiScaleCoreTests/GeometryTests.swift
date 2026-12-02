import CoreGraphics
import Testing

@testable import MultiScaleCore

/// The 125% level measured on the test display by the gate spikes.
private let level125 = LevelGeometry(
  percent: 125,
  realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
  realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
  virtualBounds: CGRect(x: 1728, y: 1117, width: 1382, height: 897),
  virtualUsable: CGRect(x: 1728, y: 1147, width: 1382, height: 867))

@Suite("Level geometry")
struct LevelGeometryTests {
  @Test("A 125% level on the test display is 1382 by 867 points")
  func virtualSizeIsWholePoints() {
    // Arrange
    let realUsable = CGSize(width: 1728, height: 1084)

    // Act
    let size = LevelGeometry.virtualUsableSize(forRealUsable: realUsable, percent: 125)

    // Assert
    #expect(size == CGSize(width: 1382, height: 867))
  }

  @Test("The scale is measured from the two sizes, not assumed to be the percentage")
  func factorsAreMeasuredPerAxis() {
    // Arrange
    let geometry = level125

    // Act
    let factorX = geometry.factorX
    let factorY = geometry.factorY

    // Assert
    #expect(abs(factorX - 1.250362) < 0.000001)
    #expect(abs(factorY - 1.250288) < 0.000001)
  }

  @Test("A point on the real display lands on the matching point of the virtual display and comes back")
  func pointRoundTrip() {
    // Arrange
    let onScreen = CGPoint(x: 864, y: 575)

    // Act
    let onVirtual = level125.toVirtual(onScreen)
    let back = level125.toReal(onVirtual)

    // Assert
    #expect(abs(onVirtual.x - 2419) < 0.001)
    #expect(abs(onVirtual.y - 1580.5) < 0.001)
    #expect(abs(back.x - 864) < 0.001)
    #expect(abs(back.y - 575) < 0.001)
  }

  @Test("The middle of the real menu bar maps to the middle of the virtual display's menu bar strip")
  func menuBarStripsCorrespond() {
    // Arrange
    let inRealMenuBar = CGPoint(x: 0, y: 16.5)

    // Act
    let onVirtual = level125.toVirtual(inRealMenuBar)
    let back = level125.toReal(onVirtual)

    // Assert
    #expect(onVirtual == CGPoint(x: 1728, y: 1132))
    #expect(back == CGPoint(x: 0, y: 16.5))
  }

  @Test("A display without a menu bar of its own maps the real menu bar to its top edge")
  func menuBarStripCanBeEmpty() {
    // Arrange
    let noStrip = LevelGeometry(
      percent: 125,
      realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
      virtualBounds: CGRect(x: 1728, y: 1117, width: 1382, height: 867),
      virtualUsable: CGRect(x: 1728, y: 1117, width: 1382, height: 867))

    // Act
    let onVirtual = noStrip.toVirtual(CGPoint(x: 0, y: 10))

    // Assert
    #expect(onVirtual == CGPoint(x: 1728, y: 1117))
  }

  @Test("The fixture's window takes the frame on the virtual display that the bridge spike measured")
  func windowFrameMatchesTheSpike() {
    // Arrange
    let onScreen = CGRect(x: 220, y: 225, width: 900, height: 632)

    // Act
    let onVirtual = level125.toVirtual(onScreen)

    // Assert
    #expect(onVirtual == CGRect(x: 1904, y: 1301, width: 720, height: 505))
  }

  @Test("A zoomed window's picture stays within one point of where the window was")
  func windowFrameRoundTrip() {
    // Arrange
    let onVirtual = CGRect(x: 1904, y: 1301, width: 720, height: 505)

    // Act
    let picture = level125.toReal(onVirtual)

    // Assert
    #expect(picture == CGRect(x: 220, y: 226, width: 900, height: 631))
  }
}

@Suite("Fit rule")
struct FitPlannerTests {
  @Test("A maximized window is asked to fill the virtual display exactly")
  func maximizedWindowFillsTheLevel() {
    // Arrange
    let maximized: [WindowID: CGRect] = [7: CGRect(x: 0, y: 33, width: 1728, height: 1084)]

    // Act
    let targets = FitPlanner.targets(onScreenFrames: maximized, geometry: level125)

    // Assert
    #expect(targets == [7: CGRect(x: 1728, y: 1147, width: 1382, height: 867)])
  }

  @Test("Windows that shrink as asked fit at the requested step")
  func shrunkWindowsFit() {
    // Arrange
    let actual: [WindowID: CGRect] = [7: CGRect(x: 1904, y: 1301, width: 720, height: 505)]

    // Act
    let verdict = FitPlanner.verdict(actual: actual, geometry: level125)

    // Assert
    #expect(verdict == .fits(shifted: [:]))
  }

  @Test("A small panel that cannot shrink simply appears larger and keeps its corner")
  func grownWindowKeepsItsCorner() {
    // Arrange: asked for 480x320, the panel stayed at its fixed 500x360.
    let actual: [WindowID: CGRect] = [7: CGRect(x: 2000, y: 1500, width: 500, height: 360)]

    // Act
    let verdict = FitPlanner.verdict(actual: actual, geometry: level125)

    // Assert
    #expect(verdict == .fits(shifted: [:]))
  }

  @Test("A grown window that would leave the screen is moved left and up just enough")
  func grownWindowIsShiftedOntoTheScreen() {
    // Arrange: the virtual usable area ends at x 3110 and y 2014.
    let actual: [WindowID: CGRect] = [7: CGRect(x: 2900, y: 1900, width: 500, height: 360)]

    // Act
    let verdict = FitPlanner.verdict(actual: actual, geometry: level125)

    // Assert
    #expect(verdict == .fits(shifted: [7: CGRect(x: 2610, y: 1654, width: 500, height: 360)]))
  }

  @Test("A window that will not go below 732 points caps a maximized app at 148%")
  func minimumHeightGivesTheFittedMaximum() {
    // Arrange: the 150% level of the test display is 1152 by 723 points.
    let level150 = LevelGeometry(
      percent: 150,
      realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
      virtualBounds: CGRect(x: 1728, y: 1117, width: 1152, height: 753),
      virtualUsable: CGRect(x: 1728, y: 1147, width: 1152, height: 723))
    let actual: [WindowID: CGRect] = [7: CGRect(x: 1728, y: 1147, width: 1152, height: 732)]

    // Act
    let verdict = FitPlanner.verdict(actual: actual, geometry: level150)

    // Assert
    #expect(verdict == .tooLarge(fittedPercent: 148))
  }

  @Test("A window whose least height is the level's height to the point fits the step")
  func aMinimumThatMeetsTheRoundedHeightFits() {
    // Arrange: 150% of a usable height of 1084 is 722.67 points, and the level's display has 723. A window that
    // cannot get lower than 723 fills it exactly.
    let level150 = LevelGeometry(
      percent: 150,
      realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
      virtualBounds: CGRect(x: 1728, y: 1117, width: 1152, height: 753),
      virtualUsable: CGRect(x: 1728, y: 1147, width: 1152, height: 723))
    let actual: [WindowID: CGRect] = [7: CGRect(x: 1728, y: 1147, width: 1152, height: 723)]

    // Act
    let verdict = FitPlanner.verdict(actual: actual, geometry: level150)

    // Assert: it fits, with nothing to shift. Compared without rounding it would be 149%.
    #expect(verdict == .fits(shifted: [:]))
  }

  @Test("The largest zoom for a window is the same whether it is asked for directly or found after a larger one was refused")
  func theFallbackUsesTheSameMeasureAsThePlacement() {
    // Arrange: a window that will not get narrower than 909.25 points, on 1000 usable points. At 110% the level is
    // 909 points wide, and the placement lets a window reach half a point over it.
    let minimum = CGSize(width: 909.25, height: 400)
    let level = LevelGeometry(
      percent: 110, realBounds: CGRect(x: 0, y: 0, width: 1000, height: 830), realUsable: CGRect(x: 0, y: 30, width: 1000, height: 800),
      virtualBounds: CGRect(x: 5000, y: 0, width: 909, height: 757), virtualUsable: CGRect(x: 5000, y: 30, width: 909, height: 727))

    // Act: asked for directly, and as the fallback after 125% was refused.
    let direct = FitPlanner.verdict(actual: [11: CGRect(x: 5000, y: 30, width: 909.25, height: 400)], geometry: level)
    let fallback = FitPlanner.largestPercent(
      minimumSize: minimum, bindsWidth: true, bindsHeight: false, realUsable: CGSize(width: 1000, height: 800), atMost: 125)

    // Assert
    #expect(direct == .fits(shifted: [:]))
    #expect(fallback == 110)
  }

  @Test("A window that is already larger than the screen cannot be zoomed at all")
  func oversizedWindowHasNoZoom() {
    // Arrange
    let minimum = CGSize(width: 2000, height: 1500)

    // Act
    let percent = FitPlanner.largestPercent(
      minimumSize: minimum, bindsWidth: true, bindsHeight: true, realUsable: CGSize(width: 1728, height: 1084),
      atMost: 110)

    // Assert
    #expect(percent == 100)
  }
}

@Suite("Zoom steps")
struct ZoomStepsTests {
  @Test("Zooming in from a fitted 148% asks for 150% again, and zooming out goes to 125%")
  func stepsAroundAFittedValue() {
    // Arrange
    let fitted = 148

    // Act
    let up = ZoomSteps.next(above: fitted)
    let down = ZoomSteps.previous(below: fitted)

    // Assert
    #expect(up == 150)
    #expect(down == 125)
  }

  @Test("There is no step above 175% and none below 100%")
  func endsOfTheScale() {
    // Arrange
    let top = 175
    let bottom = 100

    // Act
    let above = ZoomSteps.next(above: top)
    let below = ZoomSteps.previous(below: bottom)

    // Assert
    #expect(above == nil)
    #expect(below == nil)
  }

  @Test("An earlier zoom is asked for again by its step: a fitted 148% by 150%, and 125% by itself")
  func aFittedPercentageIsAskedForByItsStep() {
    // Arrange
    let applied = [125, 148, 110, 111]

    // Act
    let steps = applied.map(ZoomSteps.step(asking:))

    // Assert: a request for 148 itself would be refused as no step.
    #expect(steps == [125, 150, 110, 125])
  }

  @Test("A percentage the app had before a taken key is put back exactly: 148% as itself, a step by its name, 100% as a reset")
  func aPercentageBeforeTheKeyIsPutBackExactly() {
    // Arrange
    let before = [100, 125, 148, 95]

    // Act
    let undo = before.map(ZoomSteps.undoAction(for:))

    // Assert: the fitted 148 is exact, because the window may have grown into its step since.
    #expect(undo == [.reset, .percent(125), .exactPercent(148), .reset])
  }
}
