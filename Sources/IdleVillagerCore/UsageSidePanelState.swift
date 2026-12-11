import Foundation

/// 單一螢幕的座標資訊，供側邊面板在 Core 內選擇目標螢幕，不依賴 AppKit。
public struct SidePanelScreen: Hashable, Sendable {
    public var frame: ScreenRect
    public var visibleFrame: ScreenRect
    public var isMain: Bool

    public init(frame: ScreenRect, visibleFrame: ScreenRect, isMain: Bool = false) {
        self.frame = frame
        self.visibleFrame = visibleFrame
        self.isMain = isMain
    }
}

/// 側邊面板的目標顯示狀態：隱藏，或顯示在指定方向與螢幕座標。
public enum UsageSidePanelPresentation: Hashable, Sendable {
    case hidden
    case visible(SidePanelPlacement)

    public var isVisible: Bool {
        if case .visible = self { return true }
        return false
    }

    public var frame: ScreenRect? {
        if case .visible(let placement) = self { return placement.frame }
        return nil
    }
}

/// 計算側邊面板狀態所需的外部輸入。
public struct UsageSidePanelInput: Hashable, Sendable {
    /// 主面板視窗是否可見（由 `PopoverLifecycle.isVisible` 統一提供）。
    public var isMainPopoverVisible: Bool
    /// 使用者設定中的用量總開關。
    public var isUsageEnabled: Bool
    /// 主面板目前的螢幕座標；尚未綁定視窗時為 nil。
    public var anchorFrame: ScreenRect?
    /// 系統直接回報主面板所在的螢幕；無法取得時為 nil，改從 `availableScreens` 備援挑選。
    public var anchorScreen: SidePanelScreen?
    /// 目前所有可用螢幕清單。
    public var availableScreens: [SidePanelScreen]
    /// SwiftUI 最新量到的內容高度；未量到時為 nil。
    public var measuredContentHeight: Double?
    /// 尚未量到內容高度時，由版面估算的備選高度（例如 `fittingSize.height`）。
    public var fittedContentHeight: Double?
    /// 目前已採用的內容高度（供防抖比對；nil 表示尚未採用過量測高度）。
    public var currentHeight: Double?

    public init(
        isMainPopoverVisible: Bool,
        isUsageEnabled: Bool,
        anchorFrame: ScreenRect?,
        anchorScreen: SidePanelScreen? = nil,
        availableScreens: [SidePanelScreen],
        measuredContentHeight: Double? = nil,
        fittedContentHeight: Double? = nil,
        currentHeight: Double? = nil
    ) {
        self.isMainPopoverVisible = isMainPopoverVisible
        self.isUsageEnabled = isUsageEnabled
        self.anchorFrame = anchorFrame
        self.anchorScreen = anchorScreen
        self.availableScreens = availableScreens
        self.measuredContentHeight = measuredContentHeight
        self.fittedContentHeight = fittedContentHeight
        self.currentHeight = currentHeight
    }
}

/// 側邊面板的決策結果：要套用的顯示狀態，以及通過防抖後的新高度記憶。
public struct UsageSidePanelDecision: Hashable, Sendable {
    public var presentation: UsageSidePanelPresentation
    /// 通過防抖後應記住的內容高度（供下一次輸入的 `currentHeight` 使用）；尚未收到有效量測值時為 nil。
    public var resolvedMeasuredHeight: Double?

    public init(presentation: UsageSidePanelPresentation, resolvedMeasuredHeight: Double?) {
        self.presentation = presentation
        self.resolvedMeasuredHeight = resolvedMeasuredHeight
    }
}

/// 用量側邊面板的完整狀態決策模組。
///
/// 集中處理所有非 AppKit 的顯示與定位決策：
/// - 顯示條件：主面板可見、用量總開關開啟，且有主面板座標與可用螢幕。
/// - 螢幕三段備援：優先使用 `anchorScreen`，其次與主面板交集的螢幕，再其次主螢幕（`isMain`），最後第一個可用螢幕。
/// - 高度防抖與備援：新量測高度與目前高度差距在 0.5pt（含）以內不更新；
///   尚未量到時依序採用 `fittedContentHeight` 與 `fallbackHeight`（140pt）。
/// - 展開方向與邊界夾取：委派給 `UsageSidePanelLayout.place`，兩側都放不下時輸出 `.hidden`。
public enum UsageSidePanelState {
    /// 尚未量到或估算不到內容高度時的備援高度（pt）。
    public static let fallbackHeight: Double = 140
    /// 內容高度防抖容差（pt）：新高度與目前高度差距在此範圍內（含）時不更新。
    public static let heightDebounceTolerance: Double = 0.5

    /// 依目前輸入一次決定側邊面板應隱藏或顯示在哪個 frame。
    public static func resolve(
        _ input: UsageSidePanelInput,
        width: Double = UsageSidePanelLayout.defaultWidth,
        gap: Double = UsageSidePanelLayout.defaultGap
    ) -> UsageSidePanelDecision {
        let resolvedMeasuredHeight = debounceMeasuredHeight(
            measured: input.measuredContentHeight,
            current: input.currentHeight
        )

        guard UsageSidePanelLayout.shouldShow(
            isMainPopoverVisible: input.isMainPopoverVisible,
            isUsageEnabled: input.isUsageEnabled
        ),
            let anchorFrame = input.anchorFrame,
            let screen = selectScreen(
                anchorFrame: anchorFrame,
                anchorScreen: input.anchorScreen,
                availableScreens: input.availableScreens
            )
        else {
            return UsageSidePanelDecision(
                presentation: .hidden,
                resolvedMeasuredHeight: resolvedMeasuredHeight
            )
        }

        let panelHeight = effectiveHeight(
            resolvedMeasured: resolvedMeasuredHeight,
            fitted: input.fittedContentHeight
        )

        guard let placement = UsageSidePanelLayout.place(
            anchorFrame: anchorFrame,
            panelSize: PanelSize(width: width, height: panelHeight),
            screenVisibleFrame: screen.visibleFrame,
            gap: gap
        ) else {
            return UsageSidePanelDecision(
                presentation: .hidden,
                resolvedMeasuredHeight: resolvedMeasuredHeight
            )
        }

        return UsageSidePanelDecision(
            presentation: .visible(placement),
            resolvedMeasuredHeight: resolvedMeasuredHeight
        )
    }

    private static func debounceMeasuredHeight(measured: Double?, current: Double?) -> Double? {
        let validCurrent = current.flatMap { $0 > 0 ? $0 : nil }
        guard let measured, measured > 0 else {
            return validCurrent
        }
        if let validCurrent, abs(validCurrent - measured) <= heightDebounceTolerance {
            return validCurrent
        }
        return measured
    }

    private static func effectiveHeight(resolvedMeasured: Double?, fitted: Double?) -> Double {
        if let resolvedMeasured, resolvedMeasured > 0 {
            return resolvedMeasured
        }
        if let fitted, fitted > 0 {
            return fitted
        }
        return fallbackHeight
    }

    private static func selectScreen(
        anchorFrame: ScreenRect,
        anchorScreen: SidePanelScreen?,
        availableScreens: [SidePanelScreen]
    ) -> SidePanelScreen? {
        if let anchorScreen {
            return anchorScreen
        }
        if let intersecting = availableScreens.first(where: { $0.frame.intersects(anchorFrame) }) {
            return intersecting
        }
        if let main = availableScreens.first(where: { $0.isMain }) {
            return main
        }
        return availableScreens.first
    }
}
