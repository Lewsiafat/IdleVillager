import Foundation

/// macOS 螢幕座標系中的矩形（`x` 向右增加、`y` 向上增加）。
///
/// 以純值型別定義在 Core，不依賴 AppKit 或 CoreGraphics，讓位置計算與邊界夾取可直接做單元測試。
public struct ScreenRect: Hashable, Sendable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x
        self.y = y
        self.width = max(0, width)
        self.height = max(0, height)
    }

    public var minX: Double { x }
    public var maxX: Double { x + width }
    public var midX: Double { x + width / 2 }
    public var minY: Double { y }
    public var maxY: Double { y + height }
    public var midY: Double { y + height / 2 }

    /// 兩個矩形是否有非空重疊區域（語意等同 AppKit `NSRect.intersects`）。
    public func intersects(_ other: ScreenRect) -> Bool {
        width > 0 && height > 0 && other.width > 0 && other.height > 0 &&
            minX < other.maxX && other.minX < maxX &&
            minY < other.maxY && other.minY < maxY
    }
}

/// 側邊面板的目標尺寸。
public struct PanelSize: Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(width: Double, height: Double) {
        self.width = max(0, width)
        self.height = max(0, height)
    }
}

/// 側邊面板相對於主面板的展開方向。
public enum SidePanelEdge: Hashable, Sendable {
    case left
    case right
}

/// 側邊面板的計算結果：展開方向與夾取到螢幕可見範圍後的螢幕座標。
public struct SidePanelPlacement: Hashable, Sendable {
    public var side: SidePanelEdge
    public var frame: ScreenRect

    public init(side: SidePanelEdge, frame: ScreenRect) {
        self.side = side
        self.frame = frame
    }
}

/// 用量側邊面板的顯示與位置計算規則。
///
/// 規則：
/// - 顯示條件：主面板可見且用量總開關開啟時才顯示。
/// - 展開方向：主面板中心位於所在螢幕水平中線右方（或正好在中線上）時在主面板左方展開；
///   位於中線左方時在主面板右方展開。
/// - 垂直對齊：優先與主面板上緣對齊（macOS 座標系中 `maxY` 為上緣）。
/// - 換邊與隱藏：偏好側放不下就改放另一側；兩側都放不下就不顯示，絕不與主面板重疊。
/// - 垂直夾取：高度與 y 夾取在所在螢幕的 `visibleFrame` 內，支援多螢幕負座標、選單列與 Dock。
public enum UsageSidePanelLayout {
    /// 側邊面板預設寬度（pt）。
    public static let defaultWidth: Double = 320
    /// 側邊面板與主面板之間的預設水平間距（pt）。
    public static let defaultGap: Double = 8

    /// 目前是否應顯示用量側邊面板。
    public static func shouldShow(isMainPopoverVisible: Bool, isUsageEnabled: Bool) -> Bool {
        isMainPopoverVisible && isUsageEnabled
    }

    /// 決定側邊面板要展開在主面板的左方或右方。
    public static func preferredSide(
        anchorFrame: ScreenRect,
        screenVisibleFrame: ScreenRect
    ) -> SidePanelEdge {
        anchorFrame.midX >= screenVisibleFrame.midX ? .left : .right
    }

    /// 計算側邊面板的展開方向與螢幕座標，並確保不超出所在螢幕的可見範圍、也不與主面板重疊。
    ///
    /// 先試偏好側（中線的另一側）；放不下就改放另一側；兩側都放不下時回傳 `nil`，代表不顯示側邊面板。
    public static func place(
        anchorFrame: ScreenRect,
        panelSize: PanelSize,
        screenVisibleFrame: ScreenRect,
        gap: Double = defaultGap
    ) -> SidePanelPlacement? {
        place(
            anchorFrame: anchorFrame,
            panelSize: panelSize,
            screenVisibleFrame: screenVisibleFrame,
            preferredSide: preferredSide(anchorFrame: anchorFrame, screenVisibleFrame: screenVisibleFrame),
            gap: gap
        )
    }

    /// 與 `place(anchorFrame:panelSize:screenVisibleFrame:gap:)` 相同，但由呼叫端指定偏好側。
    public static func place(
        anchorFrame: ScreenRect,
        panelSize: PanelSize,
        screenVisibleFrame: ScreenRect,
        preferredSide: SidePanelEdge,
        gap: Double = defaultGap
    ) -> SidePanelPlacement? {
        let safeGap = max(0, gap)
        let width = panelSize.width
        let height = min(panelSize.height, screenVisibleFrame.height)
        let otherSide: SidePanelEdge = preferredSide == .left ? .right : .left

        // 優先與主面板上緣對齊；若下方空間不足（例如靠近 Dock），再向上夾回可見範圍。
        let rawY = anchorFrame.maxY - height
        let maxAllowedY = screenVisibleFrame.maxY - height
        let clampedY = min(max(rawY, screenVisibleFrame.minY), maxAllowedY)

        for side in [preferredSide, otherSide] {
            let x: Double
            switch side {
            case .left:
                x = anchorFrame.minX - safeGap - width
                guard x >= screenVisibleFrame.minX else { continue }
            case .right:
                x = anchorFrame.maxX + safeGap
                guard x + width <= screenVisibleFrame.maxX else { continue }
            }
            return SidePanelPlacement(
                side: side,
                frame: ScreenRect(x: x, y: clampedY, width: width, height: height)
            )
        }
        return nil
    }
}
