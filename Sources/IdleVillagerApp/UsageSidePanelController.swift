import AppKit
import Observation
import SwiftUI
import IdleVillagerCore

/// 非啟用、無邊框的用量側邊面板視窗。
///
/// 不允許成為 key 或 main window，確保在側邊面板上點擊或捲動時，
/// 不會搶走焦點而導致 `MenuBarExtra` 主面板自動關閉。
private final class UsageSidePanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

/// 管理貼附在 `MenuBarExtra` 主面板旁的獨立用量側邊面板。
///
/// `MenuBarExtra`（`.window` 樣式）關閉時只把視窗藏起來、不會觸發 SwiftUI 的 `onDisappear`，
/// 因此這裡直接監聽主面板 AppKit `NSWindow` 的遮蔽狀態、移動、縮放、換螢幕與關閉事件，
/// 並同時追蹤 `AppSettings.usageEnabled`，在顯示與位置計算時一律委派給 Core 的 `UsageSidePanelLayout`。
@MainActor
@Observable
final class UsageSidePanelController {
    /// 側邊面板目前是否顯示在畫面上；用來控制內容內的 `TimelineView` 是否啟用。
    private(set) var isPanelVisible = false

    @ObservationIgnored private let usageStore: UsageStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private weak var anchorWindow: NSWindow?
    @ObservationIgnored private var anchorObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var panel: UsageSidePanel?
    @ObservationIgnored private var hostingView: NSHostingView<AnyView>?
    @ObservationIgnored private var measuredContentHeight: CGFloat?
    @ObservationIgnored private var isObservingSettings = false

    static let cornerRadius: CGFloat = 12
    private static let fallbackHeight: CGFloat = 140

    init(usageStore: UsageStore, settings: AppSettings) {
        self.usageStore = usageStore
        self.settings = settings
    }

    /// 綁定到 `MenuBarExtra` 的 AppKit 視窗。
    ///
    /// 介面語言改變時 `SessionPopoverView` 會重建但仍在同一個 `NSWindow` 內，
    /// 因此若視窗相同只同步狀態與位置，不重建側邊面板。
    func attach(to window: NSWindow) {
        observeSettingsIfNeeded()
        if anchorWindow === window {
            syncVisibilityAndPosition()
            return
        }

        removeAnchorObservers()
        detachPanelFromCurrentParent()
        anchorWindow = window

        let center = NotificationCenter.default
        let visibilityNames: [Notification.Name] = [
            NSWindow.didChangeOcclusionStateNotification,
        ]
        for name in visibilityNames {
            anchorObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.syncVisibilityAndPosition() }
                }
            )
        }

        let geometryNames: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didChangeScreenNotification,
        ]
        for name in geometryNames {
            anchorObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.repositionIfVisible() }
                }
            )
        }

        anchorObservers.append(
            center.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.hidePanel() }
            }
        )

        syncVisibilityAndPosition()
    }

    /// 依主面板可見性與用量總開關同步側邊面板的顯示與位置。
    func syncVisibilityAndPosition() {
        let shouldShow = UsageSidePanelLayout.shouldShow(
            isMainPopoverVisible: isAnchorWindowVisible,
            isUsageEnabled: settings.usageEnabled
        )
        if shouldShow, let anchorWindow {
            showPanel(relativeTo: anchorWindow)
        } else {
            hidePanel()
        }
    }

    fileprivate func contentHeightChanged(_ height: CGFloat) {
        guard height > 0 else { return }
        if let current = measuredContentHeight, abs(current - height) <= 0.5 {
            return
        }
        measuredContentHeight = height
        repositionIfVisible()
    }

    private var isAnchorWindowVisible: Bool {
        guard let anchorWindow else { return false }
        return anchorWindow.isVisible && anchorWindow.occlusionState.contains(.visible)
    }

    private func showPanel(relativeTo anchorWindow: NSWindow) {
        let panel = ensurePanel()
        isPanelVisible = true
        panel.level = anchorWindow.level
        guard placePanel(relativeTo: anchorWindow, panel: panel) else { return }

        if panel.parent !== anchorWindow {
            detachPanelFromCurrentParent()
            anchorWindow.addChildWindow(panel, ordered: .above)
        }
        panel.orderFront(nil)
        panel.invalidateShadow()
    }

    private func hidePanel() {
        isPanelVisible = false
        guard let panel else { return }
        detachPanelFromCurrentParent()
        panel.orderOut(nil)
    }

    private func repositionIfVisible() {
        guard isPanelVisible, let anchorWindow, let panel else { return }
        guard UsageSidePanelLayout.shouldShow(
            isMainPopoverVisible: isAnchorWindowVisible,
            isUsageEnabled: settings.usageEnabled
        ) else {
            hidePanel()
            return
        }
        panel.level = anchorWindow.level
        // 先前因兩側都放不下而隱藏，現在放得下時重新顯示。
        if placePanel(relativeTo: anchorWindow, panel: panel), !panel.isVisible {
            showPanel(relativeTo: anchorWindow)
        }
    }

    /// 回傳側邊面板是否放得下；放不下時已將面板隱藏。
    @discardableResult
    private func placePanel(relativeTo anchorWindow: NSWindow, panel: UsageSidePanel) -> Bool {
        guard let screen = resolveScreen(for: anchorWindow) else { return false }
        let height = resolvePanelHeight()
        guard let placement = UsageSidePanelLayout.place(
            anchorFrame: ScreenRect(anchorWindow.frame),
            panelSize: PanelSize(width: UsageSidePanelLayout.defaultWidth, height: Double(height)),
            screenVisibleFrame: ScreenRect(screen.visibleFrame)
        ) else {
            // 兩側都放不下：隱藏側邊面板，避免壓住主面板。
            detachPanelFromCurrentParent()
            panel.orderOut(nil)
            return false
        }
        let targetFrame = placement.frame.nsRect
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
        }
        return true
    }

    private func resolveScreen(for window: NSWindow) -> NSScreen? {
        if let screen = window.screen {
            return screen
        }
        if let intersecting = NSScreen.screens.first(where: { $0.frame.intersects(window.frame) }) {
            return intersecting
        }
        return NSScreen.main ?? NSScreen.screens.first
    }

    private func resolvePanelHeight() -> CGFloat {
        if let measuredContentHeight, measuredContentHeight > 0 {
            return measuredContentHeight
        }
        if let hostingView {
            hostingView.layoutSubtreeIfNeeded()
            let fitted = hostingView.fittingSize.height
            if fitted > 0 {
                return fitted
            }
        }
        return Self.fallbackHeight
    }

    private func ensurePanel() -> UsageSidePanel {
        if let panel {
            return panel
        }

        let panel = UsageSidePanel(
            contentRect: NSRect(
                x: 0,
                y: 0,
                width: UsageSidePanelLayout.defaultWidth,
                height: Self.fallbackHeight
            ),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.isMovable = false
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]

        let rootView = AnyView(
            LiveUsageSidePanelView(
                usageStore: usageStore,
                settings: settings,
                controller: self
            )
        )
        let hostingView = NSHostingView(rootView: rootView)
        hostingView.wantsLayer = true
        hostingView.layer?.cornerRadius = Self.cornerRadius
        hostingView.layer?.masksToBounds = true
        panel.contentView = hostingView

        self.panel = panel
        self.hostingView = hostingView
        return panel
    }

    private func detachPanelFromCurrentParent() {
        guard let panel, let parent = panel.parent else { return }
        parent.removeChildWindow(panel)
    }

    private func removeAnchorObservers() {
        for observer in anchorObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        anchorObservers.removeAll()
    }

    private func observeSettingsIfNeeded() {
        guard !isObservingSettings else { return }
        isObservingSettings = true
        registerSettingsObservation()
    }

    private func registerSettingsObservation() {
        withObservationTracking {
            _ = settings.usageEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.registerSettingsObservation()
                self.syncVisibilityAndPosition()
            }
        }
    }
}

/// 側邊面板內的 SwiftUI 根視圖：觀察 `UsageStore`、`AppSettings` 與面板可見性，並回報實際高度。
private struct LiveUsageSidePanelView: View {
    let usageStore: UsageStore
    let settings: AppSettings
    let controller: UsageSidePanelController

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: UsageSidePanelController.cornerRadius, style: .continuous)
        UsageSectionView(
            usageSnapshot: usageStore.snapshot,
            isVisible: controller.isPanelVisible
        )
        .environment(settings)
        .id(settings.language)
        .frame(width: UsageSidePanelLayout.defaultWidth)
        .popoverBackground(settings: settings, fillOpaqueBackground: true)
        .clipShape(shape)
        .overlay(
            shape.strokeBorder(Color.primary.opacity(0.12), lineWidth: 1)
        )
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            controller.contentHeightChanged(height)
        }
    }
}

private extension ScreenRect {
    init(_ rect: NSRect) {
        self.init(
            x: Double(rect.origin.x),
            y: Double(rect.origin.y),
            width: Double(rect.size.width),
            height: Double(rect.size.height)
        )
    }

    var nsRect: NSRect {
        NSRect(x: x, y: y, width: width, height: height)
    }
}
