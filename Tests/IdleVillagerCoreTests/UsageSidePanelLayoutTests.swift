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
    func anchorRightOfMidlineExpandsLeft() throws {
        let anchor = ScreenRect(x: 1480, y: 555, width: 400, height: 500)
        let placement = try #require(UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: mainScreen,
            gap: 8
        ))

        #expect(placement.side == .left)
        #expect(placement.frame == ScreenRect(x: 1152, y: 835, width: 320, height: 220))
        #expect(placement.frame.maxY == anchor.maxY)
    }

    @Test("Anchor left of screen midline expands side panel to the right")
    func anchorLeftOfMidlineExpandsRight() throws {
        let anchor = ScreenRect(x: 80, y: 555, width: 400, height: 500)
        let placement = try #require(UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: mainScreen,
            gap: 8
        ))

        #expect(placement.side == .right)
        #expect(placement.frame == ScreenRect(x: 488, y: 835, width: 320, height: 220))
        #expect(placement.frame.maxY == anchor.maxY)
    }

    @Test("Anchor centered exactly on screen midline expands to the left")
    func anchorOnMidlineExpandsLeft() throws {
        // Screen midX = 960; anchor x = 760..1160 -> midX = 960.
        let anchor = ScreenRect(x: 760, y: 555, width: 400, height: 500)
        let placement = try #require(UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: panelSize,
            screenVisibleFrame: mainScreen,
            gap: 8
        ))

        #expect(placement.side == .left)
        #expect(placement.frame.x == 432)
    }

    @Test("Secondary display with negative coordinates computes midline and bounds correctly")
    func negativeCoordinateSecondaryDisplay() throws {
        // Left secondary display: x from -1440 to 0 (midX = -720), Dock on bottom (y starts at 60).
        let leftScreen = ScreenRect(x: -1440, y: 60, width: 1440, height: 815)

        // Anchor in right half of left screen: midX = -300 > -720 -> expands left.
        let rightHalfAnchor = ScreenRect(x: -500, y: 375, width: 400, height: 500)
        let leftPlacement = try #require(UsageSidePanelLayout.place(
            anchorFrame: rightHalfAnchor,
            panelSize: panelSize,
            screenVisibleFrame: leftScreen,
            gap: 8
        ))
        #expect(leftPlacement.side == .left)
        #expect(leftPlacement.frame.x == -828)
        #expect(leftPlacement.frame.maxY == rightHalfAnchor.maxY)

        // Anchor in left half of left screen: midX = -1200 < -720 -> expands right.
        let leftHalfAnchor = ScreenRect(x: -1400, y: 375, width: 400, height: 500)
        let rightPlacement = try #require(UsageSidePanelLayout.place(
            anchorFrame: leftHalfAnchor,
            panelSize: panelSize,
            screenVisibleFrame: leftScreen,
            gap: 8
        ))
        #expect(rightPlacement.side == .right)
        #expect(rightPlacement.frame.x == -992)
        #expect(rightPlacement.frame.maxY == leftHalfAnchor.maxY)
    }

    @Test("Clamps vertical position to stay above bottom Dock and below top menu bar")
    func clampsVerticalBounds() throws {
        let screenWithDock = ScreenRect(x: 0, y: 80, width: 1440, height: 795)

        // Anchor near bottom: anchor.maxY = 200, panel height = 220 -> rawY = -20 < 80.
        let lowAnchor = ScreenRect(x: 1000, y: 80, width: 400, height: 120)
        let lowPlacement = try #require(UsageSidePanelLayout.place(
            anchorFrame: lowAnchor,
            panelSize: panelSize,
            screenVisibleFrame: screenWithDock
        ))
        #expect(lowPlacement.frame.minY == screenWithDock.minY)
        #expect(lowPlacement.frame.maxY <= screenWithDock.maxY)

        // Anchor above visibleFrame.maxY (875): anchor.maxY = 900 -> clamped to maxY = 875.
        let highAnchor = ScreenRect(x: 1000, y: 500, width: 400, height: 400)
        let highPlacement = try #require(UsageSidePanelLayout.place(
            anchorFrame: highAnchor,
            panelSize: panelSize,
            screenVisibleFrame: screenWithDock
        ))
        #expect(highPlacement.frame.maxY == screenWithDock.maxY)
        #expect(highPlacement.frame.minY >= screenWithDock.minY)
    }

    @Test("Preferred side fits: panel stays on the side opposite the midline")
    func preferredSideFits() throws {
        let screen = ScreenRect(x: 0, y: 0, width: 1000, height: 800)
        // Anchor midX = 200 < 500 -> prefer right; right side has 1000 - 408 = 592 >= 320.
        let anchor = ScreenRect(x: 0, y: 300, width: 400, height: 500)
        let placement = try #require(UsageSidePanelLayout.place(
            anchorFrame: anchor, panelSize: panelSize, screenVisibleFrame: screen, gap: 8
        ))
        #expect(placement.side == .right)
        #expect(placement.frame.x == 408)
        #expect(!intersects(placement.frame, anchor))
    }

    @Test("Preferred side lacks space: panel flips to the other side")
    func preferredSideTooNarrowFlips() throws {
        // 依中線規則，偏好側的空間一定不小於另一側，所以用明確指定偏好側的版本驗證換邊邏輯。
        let screen = ScreenRect(x: 0, y: 0, width: 1000, height: 800)
        let anchor = ScreenRect(x: 100, y: 300, width: 400, height: 500)
        // Left space = 100 - 8 = 92 < 320; right space = 1000 - 508 = 492 >= 320.
        let placement = try #require(UsageSidePanelLayout.place(
            anchorFrame: anchor, panelSize: panelSize, screenVisibleFrame: screen,
            preferredSide: .left, gap: 8
        ))
        #expect(placement.side == .right)
        #expect(placement.frame.x == 508)
        #expect(!intersects(placement.frame, anchor))
    }

    @Test("Neither side has room: side panel is hidden")
    func neitherSideFitsHides() throws {
        // 可見寬度 900：主面板 250..650，左右各只剩 242pt，放不下 320 + 8。
        let screen = ScreenRect(x: 0, y: 0, width: 900, height: 800)
        let anchor = ScreenRect(x: 250, y: 300, width: 400, height: 500)
        #expect(UsageSidePanelLayout.place(
            anchorFrame: anchor, panelSize: panelSize, screenVisibleFrame: screen, gap: 8
        ) == nil)
        // 主面板接近中線：1440 寬螢幕上 520..920，左 512 可放；確認不重疊。
        let wide = ScreenRect(x: 0, y: 0, width: 1440, height: 800)
        let nearMid = ScreenRect(x: 520, y: 300, width: 400, height: 500)
        let placed = try #require(UsageSidePanelLayout.place(
            anchorFrame: nearMid, panelSize: panelSize, screenVisibleFrame: wide, gap: 8
        ))
        #expect(!intersects(placed.frame, nearMid))
    }

    @Test("Side panel frame never intersects the main panel")
    func neverIntersectsAnchor() throws {
        let screens = [
            ScreenRect(x: 0, y: 0, width: 800, height: 800),
            ScreenRect(x: 0, y: 0, width: 1000, height: 800),
            ScreenRect(x: -1440, y: 0, width: 1440, height: 900),
            ScreenRect(x: 0, y: 0, width: 1920, height: 1055),
        ]
        for screen in screens {
            var x = screen.minX
            while x + 400 <= screen.maxX {
                let anchor = ScreenRect(x: x, y: 200, width: 400, height: 500)
                if let placement = UsageSidePanelLayout.place(
                    anchorFrame: anchor, panelSize: panelSize, screenVisibleFrame: screen, gap: 8
                ) {
                    #expect(!intersects(placement.frame, anchor), "screen \(screen) anchor x \(x)")
                    #expect(placement.frame.minX >= screen.minX && placement.frame.maxX <= screen.maxX)
                }
                x += 10
            }
        }
    }

    @Test("Panel wider than screen visible frame is hidden")
    func oversizedPanelHidden() throws {
        let tinyScreen = ScreenRect(x: 20, y: 40, width: 250, height: 180)
        let anchor = ScreenRect(x: 150, y: 80, width: 100, height: 100)
        #expect(UsageSidePanelLayout.place(
            anchorFrame: anchor,
            panelSize: PanelSize(width: 320, height: 400),
            screenVisibleFrame: tinyScreen
        ) == nil)
    }

    private func intersects(_ a: ScreenRect, _ b: ScreenRect) -> Bool {
        a.minX < b.maxX && b.minX < a.maxX && a.minY < b.maxY && b.minY < a.maxY
    }
}
