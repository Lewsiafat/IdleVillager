import Testing
@testable import IdleVillagerCore

@Suite("UsageSidePanelLayout")
struct UsageSidePanelLayoutTests {
    private let mainScreen = ScreenRect(x: 0, y: 0, width: 1920, height: 1055)
    private let panelSize = PanelSize(width: 320, height: 220)

    @Test("Visibility requires both main popover visible and usage enabled")
    func shouldShowRequiresBothConditions() {
        #expect(UsageSidePanelLayout.shouldShow(isMainPopoverVisible: true, isUsageEnabled: true))
        #expect(!UsageSidePanelLayout.shouldShow(isMainPopoverVisible: false, isUsageEnabled: true))
        #expect(!UsageSidePanelLayout.shouldShow(isMainPopoverVisible: true, isUsageEnabled: false))
        #expect(!UsageSidePanelLayout.shouldShow(isMainPopoverVisible: false, isUsageEnabled: false))
    }

    @Test("Anchor right of screen midline expands side panel to the left")
    func anchorRightOfMidlineExpandsLeft() {
        let anchor = ScreenRect(x: 1480, y: 555, width: 400, height: 500)
        let placement = UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: mainScreen,
            gap: 8
        )

        #expect(placement.side == .left)
        #expect(placement.frame == ScreenRect(x: 1152, y: 835, width: 320, height: 220))
        #expect(placement.frame.maxY == anchor.maxY)
    }

    @Test("Anchor left of screen midline expands side panel to the right")
    func anchorLeftOfMidlineExpandsRight() {
        let anchor = ScreenRect(x: 80, y: 555, width: 400, height: 500)
        let placement = UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: mainScreen,
            gap: 8
        )

        #expect(placement.side == .right)
        #expect(placement.frame == ScreenRect(x: 488, y: 835, width: 320, height: 220))
        #expect(placement.frame.maxY == anchor.maxY)
    }

    @Test("Anchor centered exactly on screen midline expands to the left")
    func anchorOnMidlineExpandsLeft() {
        // Screen midX = 960; anchor x = 760..1160 -> midX = 960.
        let anchor = ScreenRect(x: 760, y: 555, width: 400, height: 500)
        let placement = UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: mainScreen,
            gap: 8
        )

        #expect(placement.side == .left)
        #expect(placement.frame.x == 432)
    }

    @Test("Secondary display with negative coordinates computes midline and bounds correctly")
    func negativeCoordinateSecondaryDisplay() {
        // Left secondary display: x from -1440 to 0 (midX = -720), Dock on bottom (y starts at 60).
        let leftScreen = ScreenRect(x: -1440, y: 60, width: 1440, height: 815)

        // Anchor in right half of left screen: midX = -300 > -720 -> expands left.
        let rightHalfAnchor = ScreenRect(x: -500, y: 375, width: 400, height: 500)
        let leftPlacement = UsageSidePanelLayout.place(
            anchorFrame: rightHalfAnchor,
            panelSize: panelSize,
            screenVisibleFrame: leftScreen,
            gap: 8
        )
        #expect(leftPlacement.side == .left)
        #expect(leftPlacement.frame.x == -828)
        #expect(leftPlacement.frame.maxY == rightHalfAnchor.maxY)

        // Anchor in left half of left screen: midX = -1200 < -720 -> expands right.
        let leftHalfAnchor = ScreenRect(x: -1400, y: 375, width: 400, height: 500)
        let rightPlacement = UsageSidePanelLayout.place(
            anchorFrame: leftHalfAnchor,
            panelSize: panelSize,
            screenVisibleFrame: leftScreen,
            gap: 8
        )
        #expect(rightPlacement.side == .right)
        #expect(rightPlacement.frame.x == -992)
        #expect(rightPlacement.frame.maxY == leftHalfAnchor.maxY)
    }

    @Test("Clamps left expansion to screen minX when narrow screen lacks space")
    func clampsHorizontalLeftOverflow() {
        let narrowScreen = ScreenRect(x: 100, y: 0, width: 600, height: 800)
        // Screen midX = 400; anchor midX = 500 -> left; rawX = 300 - 8 - 320 = -28 < 100.
        let anchor = ScreenRect(x: 300, y: 300, width: 400, height: 500)
        let placement = UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: narrowScreen,
            gap: 8
        )

        #expect(placement.side == .left)
        #expect(placement.frame.minX == narrowScreen.minX)
        #expect(placement.frame.maxX <= narrowScreen.maxX)
    }

    @Test("Clamps right expansion to screen maxX when narrow screen lacks space")
    func clampsHorizontalRightOverflow() {
        let narrowScreen = ScreenRect(x: 100, y: 0, width: 600, height: 800)
        // Screen midX = 400; anchor midX = 300 -> right; rawX = 500 + 8 = 508, maxX = 828 > 700.
        let anchor = ScreenRect(x: 100, y: 300, width: 400, height: 500)
        let placement = UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: narrowScreen,
            gap: 8
        )

        #expect(placement.side == .right)
        #expect(placement.frame.maxX == narrowScreen.maxX)
        #expect(placement.frame.minX >= narrowScreen.minX)
    }

    @Test("Clamps vertical position to stay above bottom Dock and below top menu bar")
    func clampsVerticalBounds() {
        let screenWithDock = ScreenRect(x: 0, y: 80, width: 1440, height: 795)

        // Anchor near bottom: anchor.maxY = 200, panel height = 220 -> rawY = -20 < 80.
        let lowAnchor = ScreenRect(x: 1000, y: 80, width: 400, height: 120)
        let lowPlacement = UsageSidePanelLayout.place(
            anchorFrame: lowAnchor,
            panelSize: panelSize,
            screenVisibleFrame: screenWithDock
        )
        #expect(lowPlacement.frame.minY == screenWithDock.minY)
        #expect(lowPlacement.frame.maxY <= screenWithDock.maxY)

        // Anchor above visibleFrame.maxY (875): anchor.maxY = 900 -> clamped to maxY = 875.
        let highAnchor = ScreenRect(x: 1000, y: 500, width: 400, height: 400)
        let highPlacement = UsageSidePanelLayout.place(
            anchorFrame: highAnchor,
            panelSize: panelSize,
            screenVisibleFrame: screenWithDock
        )
        #expect(highPlacement.frame.maxY == screenWithDock.maxY)
        #expect(highPlacement.frame.minY >= screenWithDock.minY)
    }

    @Test("Panel larger than screen visible frame is clamped to screen dimensions")
    func clampsOversizedPanelToScreen() {
        let tinyScreen = ScreenRect(x: 20, y: 40, width: 250, height: 180)
        let anchor = ScreenRect(x: 150, y: 80, width: 100, height: 100)
        let placement = UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: PanelSize(width: 320, height: 400),
            screenVisibleFrame: tinyScreen
        )

        #expect(placement.frame == tinyScreen)
    }
}
