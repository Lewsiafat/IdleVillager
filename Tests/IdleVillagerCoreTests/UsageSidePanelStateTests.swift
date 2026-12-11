import Foundation
import Testing
@testable import IdleVillagerCore

@Suite("UsageSidePanelState")
struct UsageSidePanelStateTests {
    private let mainScreen = SidePanelScreen(
        frame: ScreenRect(x: 0, y: 0, width: 1920, height: 1080),
        visibleFrame: ScreenRect(x: 0, y: 0, width: 1920, height: 1055),
        isMain: true
    )

    private let leftSecondaryScreen = SidePanelScreen(
        frame: ScreenRect(x: -1440, y: 0, width: 1440, height: 900),
        visibleFrame: ScreenRect(x: -1440, y: 60, width: 1440, height: 815),
        isMain: false
    )

    private let rightAnchor = ScreenRect(x: 1480, y: 555, width: 400, height: 500)

    // MARK: 顯示條件

    @Test("Hides when main popover is not visible")
    func hidesWhenMainPopoverInvisible() {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: false,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 220
        ))

        #expect(decision.presentation == .hidden)
        #expect(decision.presentation.isVisible == false)
        #expect(decision.presentation.frame == nil)
    }

    @Test("Hides when usage setting is disabled")
    func hidesWhenUsageDisabled() {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: false,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 220
        ))

        #expect(decision.presentation == .hidden)
    }

    @Test("Hides when anchor frame is missing")
    func hidesWhenAnchorFrameMissing() {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: nil,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 220
        ))

        #expect(decision.presentation == .hidden)
    }

    @Test("Visibility tracks PopoverLifecycle as single source of truth")
    @MainActor
    func tracksPopoverLifecycleVisibility() async {
        let adapter = FakeHerdrAdapter(snapshot: .demo)
        adapter.finish()
        let store = SessionStore(adapter: adapter)
        await store.start()
        let lifecycle = PopoverLifecycle(focusCoordinator: FocusCoordinator(store: store, adapter: adapter))

        let initiallyHidden = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: lifecycle.isVisible,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 220
        ))
        #expect(initiallyHidden.presentation == .hidden)

        lifecycle.visibilityChanged(true)
        let shown = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: lifecycle.isVisible,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 220
        ))
        #expect(shown.presentation.isVisible)

        lifecycle.visibilityChanged(false)
        let hiddenAgain = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: lifecycle.isVisible,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 220
        ))
        #expect(hiddenAgain.presentation == .hidden)
    }

    // MARK: 多螢幕選擇與 fallback

    @Test("Prefers explicit anchor screen over available screens list")
    func prefersAnchorScreen() throws {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: ScreenRect(x: -500, y: 375, width: 400, height: 500),
            anchorScreen: leftSecondaryScreen,
            availableScreens: [mainScreen, leftSecondaryScreen],
            measuredContentHeight: 220
        ))

        let frame = try #require(decision.presentation.frame)
        #expect(frame == ScreenRect(x: -828, y: 655, width: 320, height: 220))
    }

    @Test("Falls back to intersecting screen when anchorScreen is nil")
    func fallsBackToIntersectingScreen() throws {
        let anchorOnSecondary = ScreenRect(x: -500, y: 375, width: 400, height: 500)
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: anchorOnSecondary,
            anchorScreen: nil,
            availableScreens: [mainScreen, leftSecondaryScreen],
            measuredContentHeight: 220
        ))

        guard case .visible(let placement) = decision.presentation else {
            Issue.record("Expected visible placement on secondary screen")
            return
        }
        #expect(placement.side == .left)
        #expect(placement.frame == ScreenRect(x: -828, y: 655, width: 320, height: 220))
    }

    @Test("Falls back to main screen when no screen intersects anchor")
    func fallsBackToMainScreenWhenNoIntersection() throws {
        // Anchor is far above main screen (y = 2000), so it intersects neither screen,
        // but horizontally sits within mainScreen (x = 1480..1880).
        let offscreenAnchor = ScreenRect(x: 1480, y: 2000, width: 400, height: 200)
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: offscreenAnchor,
            anchorScreen: nil,
            availableScreens: [leftSecondaryScreen, mainScreen],
            measuredContentHeight: 220
        ))

        guard case .visible(let placement) = decision.presentation else {
            Issue.record("Expected visible placement using main screen fallback")
            return
        }
        #expect(placement.side == .left)
        #expect(placement.frame.x == 1152)
        #expect(placement.frame.maxY == mainScreen.visibleFrame.maxY)
    }

    @Test("Falls back to first available screen when no screen is marked main")
    func fallsBackToFirstScreenWhenNoMainScreen() throws {
        let nonMainScreen = SidePanelScreen(
            frame: ScreenRect(x: 0, y: 0, width: 1920, height: 1080),
            visibleFrame: ScreenRect(x: 0, y: 0, width: 1920, height: 1055),
            isMain: false
        )
        let offscreenAnchor = ScreenRect(x: 1480, y: 2000, width: 400, height: 200)
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: offscreenAnchor,
            anchorScreen: nil,
            availableScreens: [nonMainScreen, leftSecondaryScreen],
            measuredContentHeight: 220
        ))

        let frame = try #require(decision.presentation.frame)
        #expect(frame.x == 1152)
        #expect(frame.maxY == nonMainScreen.visibleFrame.maxY)
    }

    @Test("Hides when no screens are available")
    func hidesWhenNoScreensAvailable() {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: nil,
            availableScreens: [],
            measuredContentHeight: 220
        ))

        #expect(decision.presentation == .hidden)
    }

    // MARK: 高度防抖與 fallback 高度

    @Test("Uses fallbackHeight when neither measured nor fitted height is available")
    func usesFallbackHeightWhenNoHeightsAvailable() throws {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen]
        ))

        let frame = try #require(decision.presentation.frame)
        #expect(frame.height == UsageSidePanelState.fallbackHeight)
        #expect(decision.resolvedMeasuredHeight == nil)
    }

    @Test("Uses fittedContentHeight before falling back to fallbackHeight")
    func usesFittedContentHeightWhenUnmeasured() throws {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            fittedContentHeight: 210
        ))

        let frame = try #require(decision.presentation.frame)
        #expect(frame.height == 210)
        #expect(decision.resolvedMeasuredHeight == nil)
    }

    @Test("Debounces height changes within 0.5pt and updates beyond 0.5pt")
    func debouncesMeasuredHeightChanges() throws {
        // Initial measurement is adopted.
        let initial = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 240,
            currentHeight: nil
        ))
        #expect(initial.resolvedMeasuredHeight == 240)
        #expect(try #require(initial.presentation.frame).height == 240)

        // Small jitter (+0.3pt) is ignored.
        let jitterPlus = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 240.3,
            currentHeight: initial.resolvedMeasuredHeight
        ))
        #expect(jitterPlus.resolvedMeasuredHeight == 240)
        #expect(try #require(jitterPlus.presentation.frame).height == 240)

        // Boundary (+0.5pt and -0.5pt) is still debounced.
        let atBoundaryPlus = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 240.5,
            currentHeight: 240
        ))
        #expect(atBoundaryPlus.resolvedMeasuredHeight == 240)

        let atBoundaryMinus = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 239.5,
            currentHeight: 240
        ))
        #expect(atBoundaryMinus.resolvedMeasuredHeight == 240)

        // Change beyond 0.5pt updates height.
        let meaningful = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 240.6,
            currentHeight: 240
        ))
        #expect(meaningful.resolvedMeasuredHeight == 240.6)
        #expect(try #require(meaningful.presentation.frame).height == 240.6)
    }

    @Test("Ignores non-positive measured heights and preserves current height")
    func ignoresNonPositiveMeasuredHeights() throws {
        let decision = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            measuredContentHeight: 0,
            currentHeight: 260
        ))

        #expect(decision.resolvedMeasuredHeight == 260)
        #expect(try #require(decision.presentation.frame).height == 260)
    }

    // MARK: 主面板移動後重新定位

    @Test("Repositions and flips side when main panel moves across screen midline")
    func repositionsWhenMainPanelMoves() throws {
        let onRight = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: ScreenRect(x: 1480, y: 555, width: 400, height: 500),
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            currentHeight: 220
        ))
        guard case .visible(let rightPlacement) = onRight.presentation else {
            Issue.record("Expected visible placement on left side")
            return
        }
        #expect(rightPlacement.side == .left)
        #expect(rightPlacement.frame == ScreenRect(x: 1152, y: 835, width: 320, height: 220))

        // Main panel moves to left side of the screen.
        let onLeft = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: ScreenRect(x: 80, y: 500, width: 400, height: 500),
            anchorScreen: mainScreen,
            availableScreens: [mainScreen],
            currentHeight: onRight.resolvedMeasuredHeight
        ))
        guard case .visible(let leftPlacement) = onLeft.presentation else {
            Issue.record("Expected visible placement on right side")
            return
        }
        #expect(leftPlacement.side == .right)
        #expect(leftPlacement.frame == ScreenRect(x: 488, y: 780, width: 320, height: 220))
    }

    @Test("Transitions from hidden to visible when anchor moves to a spacious spot")
    func transitionsFromHiddenToVisibleAfterMoving() throws {
        let narrowScreen = SidePanelScreen(
            frame: ScreenRect(x: 0, y: 0, width: 900, height: 800),
            visibleFrame: ScreenRect(x: 0, y: 0, width: 900, height: 800),
            isMain: true
        )
        // Centered on 900pt screen: 250pt left, 250pt right -> neither fits 320 + 8.
        let cramped = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: ScreenRect(x: 250, y: 300, width: 400, height: 500),
            anchorScreen: narrowScreen,
            availableScreens: [narrowScreen],
            currentHeight: 220
        ))
        #expect(cramped.presentation == .hidden)

        // Anchor moves to left edge: right side now has 500pt -> fits.
        let roomy = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: ScreenRect(x: 20, y: 300, width: 400, height: 500),
            anchorScreen: narrowScreen,
            availableScreens: [narrowScreen],
            currentHeight: cramped.resolvedMeasuredHeight
        ))
        guard case .visible(let placement) = roomy.presentation else {
            Issue.record("Expected panel to reappear once space is available")
            return
        }
        #expect(placement.side == .right)
        #expect(placement.frame.x == 428)
    }

    @Test("Repositions onto secondary display when main panel moves to another screen")
    func repositionsAcrossDisplays() throws {
        let onMain = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: rightAnchor,
            anchorScreen: nil,
            availableScreens: [mainScreen, leftSecondaryScreen],
            currentHeight: 220
        ))
        #expect(try #require(onMain.presentation.frame).x == 1152)

        let movedToSecondary = UsageSidePanelState.resolve(UsageSidePanelInput(
            isMainPopoverVisible: true,
            isUsageEnabled: true,
            anchorFrame: ScreenRect(x: -1400, y: 375, width: 400, height: 500),
            anchorScreen: nil,
            availableScreens: [mainScreen, leftSecondaryScreen],
            currentHeight: onMain.resolvedMeasuredHeight
        ))
        guard case .visible(let placement) = movedToSecondary.presentation else {
            Issue.record("Expected placement on secondary display")
            return
        }
        #expect(placement.side == .right)
        #expect(placement.frame == ScreenRect(x: -992, y: 655, width: 320, height: 220))
    }
}
