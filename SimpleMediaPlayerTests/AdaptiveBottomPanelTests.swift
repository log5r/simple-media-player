import CoreGraphics
import Foundation
import Testing
@testable import SimpleMediaPlayer

@MainActor
struct AdaptiveBottomPanelTests {
    @Test(arguments: [LEDPanelSide.left, .right], [CGFloat(664), CGFloat(867), CGFloat(900), CGFloat(1_400)])
    func wideDeckAllocatesExactlyHalfItsSafeWidthToTheLED(side: LEDPanelSide, width: CGFloat) {
        let bounds = CGRect(x: 17, y: 11, width: width, height: 216)
        let placement = AdaptiveBottomPanelPlacement.make(in: bounds, avoiding: [], side: side, layout: .ledHalf)

        #expect(placement.controls.width == bounds.width / 2)
        #expect(placement.display.width == bounds.width / 2)
        #expect(side == .left ? placement.display.maxX == placement.controls.minX :
                    placement.controls.maxX == placement.display.minX)
        #expect(placement.controls.width >= AdaptiveBottomPanelMetrics.minimumControlWidth)
        #expect(bounds.contains(placement.controls))
        #expect(bounds.contains(placement.display))
    }

    @Test func narrowDeckStacksWithoutReducingTheControlsTouchTargets() {
        let width: CGFloat = 500
        let height = AdaptiveBottomPanelMetrics.height(width: width, layout: .ledHalf)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let placement = AdaptiveBottomPanelPlacement.make(in: bounds, avoiding: [], side: .left, layout: .ledHalf)

        #expect(placement.display.height == 153)
        #expect(placement.controls.height == 216)
        #expect(placement.display.maxY == placement.controls.minY)
        #expect(placement.controls.width == width)

        let panelSize = CGSize(width: width + 84, height: height + 34)
        let display = placement.displayFrame(in: bounds, extendingTo: panelSize, avoiding: [])
        #expect(display.maxX == panelSize.width)
        #expect(display.maxY == placement.controls.minY)
    }

    @Test(arguments: [CGFloat(500), CGFloat(867)])
    func openLandscapeSeekAlignsWithControlsAndLEDPlate(width: CGFloat) {
        let height = AdaptiveBottomPanelMetrics.height(width: width, layout: .ledHalf)
        let bounds = CGRect(x: 17, y: 44, width: width, height: height)
        let reserved = CGRect(x: 17, y: 44, width: 10, height: height)
        let placement = AdaptiveBottomPanelPlacement.make(
            in: bounds, avoiding: [reserved], side: .right, layout: .ledHalf
        )

        #expect(placement.seekRange == 35..<(bounds.maxX - 7))
    }

    @Test func openLandscapeLEDExtendsOnlyIntoUnobstructedSpace() {
        let bounds = CGRect(x: 0, y: 44, width: 867, height: 216)
        let placement = AdaptiveBottomPanelPlacement.make(in: bounds, avoiding: [], side: .right, layout: .ledHalf)
        let panelSize = CGSize(width: 951, height: 294)
        let display = placement.displayFrame(in: bounds, extendingTo: panelSize, avoiding: [])
        #expect(display == CGRect(x: 433.5, y: 44, width: 517.5, height: 250))

        let cornerOcclusion = CGRect(x: 880, y: 270, width: 60, height: 24)
        let clearDisplay = placement.displayFrame(in: bounds, extendingTo: panelSize, avoiding: [cornerOcclusion])
        #expect(clearDisplay.maxX == panelSize.width)
        #expect(clearDisplay.maxY == bounds.maxY)

        let sideOcclusion = CGRect(x: 880, y: 44, width: 60, height: 40)
        let narrowDisplay = placement.displayFrame(in: bounds, extendingTo: panelSize, avoiding: [sideOcclusion])
        #expect(narrowDisplay.maxX == bounds.maxX)
        #expect(narrowDisplay.maxY == panelSize.height)
    }

    @Test func equalHalvesRequireEnoughSpaceForBothTouchControlRegions() {
        let minimumWidth = AdaptiveBottomPanelMetrics.minimumSplitWidth
        #expect(minimumWidth == 664)
        #expect(AdaptiveBottomPanelMetrics.height(width: minimumWidth - 1, layout: .ledHalf) == 369)
        #expect(AdaptiveBottomPanelMetrics.height(width: minimumWidth, layout: .ledHalf) == 216)
        #expect(AdaptiveBottomPanelMetrics.height(width: 1_400, layout: .ledHalf) == 216)
    }

    @Test func compactButtonRowsKeepTouchTargetsWhenMetersMoveElsewhere() {
        #expect(AdaptiveBottomPanelMetrics.controlHeight(width: 332, layout: .ledHalf, showsMeters: false) == 112)
        #expect(AdaptiveBottomPanelMetrics.controlHeight(width: 667, layout: .ledHalf, showsMeters: false) == 112)
        #expect(AdaptiveBottomPanelMetrics.controlHeight(width: 433.5, layout: .ledHalf) == 216)
    }

    @Test func outputControlsGainATouchRowWhenTheVolumeRowIsTooNarrow() {
        #expect(AdaptiveBottomPanelMetrics.controlHeight(width: 381, layout: .ledHalf,
                                                        showsOutputControls: true) == 268)
        #expect(AdaptiveBottomPanelMetrics.controlHeight(width: 382, layout: .ledHalf,
                                                        showsOutputControls: true) == 216)
        #expect(AdaptiveBottomPanelMetrics.controlHeight(width: 381, layout: .ledHalf,
                                                        showsMeters: false, showsOutputControls: true) == 164)
        #expect(AdaptiveBottomPanelMetrics.height(width: 764, layout: .ledHalf,
                                                 showsOutputControls: true) == 216)
    }

    @Test(arguments: [CGFloat(500), CGFloat(900)])
    func classicDisplayKeepsItsStandardDisplayHeight(width: CGFloat) {
        let height = AdaptiveBottomPanelMetrics.height(width: width, layout: .classic)
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let placement = AdaptiveBottomPanelPlacement.make(in: bounds, avoiding: [], side: .right, layout: .classic)

        #expect(placement.display.height == 117)
        #expect(placement.controls.height == AdaptiveBottomPanelMetrics.controlHeight(width: width, layout: .classic))
        #expect(placement.display.maxY == placement.controls.minY)
    }

    @Test(arguments: [LEDPanelSide.left, .right])
    func verticalDivisionPlacesEachPanelOnOneSide(side: LEDPanelSide) {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 236)
        let division = CGRect(x: 438, y: 0, width: 24, height: 236)
        let placement = AdaptiveBottomPanelPlacement.make(
            in: bounds, avoiding: [division], side: side, layout: .ledHalf
        )

        #expect(!overlaps(placement.controls, division))
        #expect(!overlaps(placement.display, division))
        #expect(side == .left ? placement.display.maxX <= division.minX :
                    placement.display.minX >= division.maxX)
    }

    @Test func horizontalDivisionPlacesDisplayAboveControls() {
        let bounds = CGRect(x: 0, y: 0, width: 700, height: 236)
        let division = CGRect(x: 0, y: 108, width: 700, height: 20)
        let placement = AdaptiveBottomPanelPlacement.make(
            in: bounds, avoiding: [division], side: .right, layout: .ledHalf
        )

        #expect(placement.display.maxY <= division.minY)
        #expect(placement.controls.minY >= division.maxY)
    }

    @Test func verticalDivisionHeightConvergesUsingTheLocalControlWidth() {
        // Duo Simulator, Book landscape: ReservedRegion.frame already includes 20 pt leading/trailing margins.
        let division = CGRect(x: 455.5, y: -500, width: 40, height: 1_500)
        for height in [CGFloat(180), CGFloat(216)] {
            let bounds = CGRect(x: 0, y: 0, width: 951, height: height)
            let placement = AdaptiveBottomPanelPlacement.make(
                in: bounds, avoiding: [division], side: .right, layout: .ledHalf
            )
            let width = placement.controlWidthForVerticalDivision(in: bounds, divisionFrames: [division])
            #expect(width == 455.5)
            #expect(placement.display.width == 455.5)
            #expect(placement.controls.maxX == division.minX)
            #expect(placement.display.minX == division.maxX)
            #expect(AdaptiveBottomPanelMetrics.height(width: 951, layout: .ledHalf, dividedControlWidth: width) == 216)
        }
        #expect(AdaptiveBottomPanelMetrics.height(width: 951, layout: .ledHalf, dividedControlWidth: nil) == 216)
    }

    @Test func horizontalDivisionDoesNotDriveAHeightFeedbackLoop() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 180)
        let division = CGRect(x: 0, y: 60, width: 900, height: 60)
        let placement = AdaptiveBottomPanelPlacement.make(
            in: bounds, avoiding: [division], side: .right, layout: .ledHalf
        )
        #expect(placement.controlWidthForVerticalDivision(in: bounds, divisionFrames: [division]) == nil)
    }

    @Test func occlusionAndMultipleReservationsLeaveDisjointSafeRectangles() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 236)
        let reservations = [CGRect(x: 850, y: 0, width: 50, height: 50),
                            CGRect(x: 438, y: 0, width: 24, height: 236)]
        let frames = DeckSafeRegions.frames(in: bounds, avoiding: reservations)

        for frame in frames {
            #expect(bounds.contains(frame))
            for reservation in reservations {
                #expect(!overlaps(frame, reservation))
            }
        }
        for (index, frame) in frames.enumerated() {
            for other in frames.dropFirst(index + 1) {
                #expect(!overlaps(frame, other))
            }
        }
    }

    @Test func absentAndOutsideRegionsPreserveTheNormalLayout() {
        let bounds = CGRect(x: 0, y: 0, width: 900, height: 180)
        let outside = CGRect(x: 20, y: 200, width: 20, height: 20)
        #expect(DeckSafeRegions.frames(in: bounds, avoiding: [outside]) == [bounds])
        #expect(DeckSafeRegions.frames(in: bounds, avoiding: [bounds]).isEmpty)
    }

    @Test func seekCompletionRequiresTheSameItemAndPlaybackGeneration() {
        let itemID = UUID()
        let target = PlaybackSeekTarget(itemID: itemID, generation: 7)

        #expect(target.isValid(itemID: itemID, generation: 7))
        #expect(!target.isValid(itemID: UUID(), generation: 7))
        #expect(!target.isValid(itemID: nil, generation: 7))
        #expect(!target.isValid(itemID: itemID, generation: 8))
        #expect(!PlaybackSeekTarget(itemID: nil, generation: 7).isValid(itemID: nil, generation: 7))
    }

    private func overlaps(_ first: CGRect, _ second: CGRect) -> Bool {
        let intersection = first.intersection(second)
        return !intersection.isNull && intersection.width > 0 && intersection.height > 0
    }
}
