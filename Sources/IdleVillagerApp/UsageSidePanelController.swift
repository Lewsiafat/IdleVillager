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

/// 貼附在 `MenuBarExtra` 主面板旁的用量側邊面板 AppKit adapter。
///
/// 所有顯示條件、螢幕三段備援、高度防抖、備援高度與位置計算都委派給 Core 的 `UsageSidePanelState`；
/// 主面板可見性統一取自 `PopoverLifecycle.isVisible`，這裡不自行監聽 occlusion 通知。
/// 本類別只負責收集視窗與螢幕輸入、套用決策結果，以及管理 `NSPanel` 與 child window 掛載。
@MainActor
@Observable
final class UsageSidePanelController {
    /// 側邊面板目前是否顯示在畫面上；用來控制內容內的 `TimelineView` 是否啟用。
    private(set) var isPanelVisible = false

    @ObservationIgnored private let usageStore: UsageStore
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let popoverLifecycle: PopoverLifecycle
    @ObservationIgnored private weak var anchorWindow: NSWindow?
    @ObservationIgnored private var geometryObservers: [any NSObjectProtocol] = []
    @ObservationIgnored private var panel: UsageSidePanel?
    @ObservationIgnored private var hostingView: NSHostingView<AnyView>?
    @ObservationIgnored private var currentHeight: Double?
    @ObservationIgnored private var isObservingState = false

    static let cornerRadius: CGFloat = 12

    init(usageStore: UsageStore, settings: AppSettings, popoverLifecycle: PopoverLifecycle) {
        self.usageStore = usageStore
        self.settings = settings
        self.popoverLifecycle = popoverLifecycle
    }

    /// 綁定到 `MenuBarExtra` 的 AppKit 視窗。
    ///
    /// 介面語言改變時 `SessionPopoverView` 會重建但仍在同一個 `NSWindow` 內，
    /// 因此若視窗相同只同步狀態與位置，不重建側邊面板。
    func attach(to window: NSWindow) {
        observeStateIfNeeded()
        if anchorWindow === window {
            sync()
            return
        }

        removeGeometryObservers()
        detachPanelFromCurrentParent()
        anchorWindow = window

        let center = NotificationCenter.default
        let geometryNames: [Notification.Name] = [
            NSWindow.didMoveNotification,
            NSWindow.didResizeNotification,
            NSWindow.didChangeScreenNotification,
        ]
        for name in geometryNames {
            geometryObservers.append(
                center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.sync() }
                }
            )
        }

        sync()
    }

    /// 收集外部輸入交給 Core 決策，再將結果套用到 `NSPanel`。
    func sync(measuredHeight: Double? = nil) {
        var decision = resolveDecision(measuredHeight: measuredHeight)
        currentHeight = decision.resolvedMeasuredHeight

        guard case .visible(var placement) = decision.presentation, let anchorWindow else {
            hidePanel()
            return
        }

        let isNewPanel = panel == nil
        let panel = ensurePanel()
        if isNewPanel, currentHeight == nil {
            decision = resolveDecision(measuredHeight: measuredHeight)
            currentHeight = decision.resolvedMeasuredHeight
            guard case .visible(let fittedPlacement) = decision.presentation else {
                hidePanel()
                return
            }
            placement = fittedPlacement
        }

        applyVisible(placement: placement, relativeTo: anchorWindow, panel: panel)
    }

    fileprivate func contentHeightChanged(_ height: CGFloat) {
        sync(measuredHeight: Double(height))
    }

    private func resolveDecision(measuredHeight: Double?) -> UsageSidePanelDecision {
        let input = UsageSidePanelInput(
            isMainPopoverVisible: popoverLifecycle.isVisible,
            isUsageEnabled: settings.usageEnabled,
            anchorFrame: anchorWindow.map { ScreenRect($0.frame) },
            anchorScreen: anchorWindow?.screen.map { SidePanelScreen($0) },
            availableScreens: NSScreen.screens.map { SidePanelScreen($0) },
            measuredContentHeight: measuredHeight,
            fittedContentHeight: fittedContentHeight(),
            currentHeight: currentHeight
        )
        return UsageSidePanelState.resolve(input)
    }

    private func fittedContentHeight() -> Double? {
        guard currentHeight == nil, let hostingView else { return nil }
        hostingView.layoutSubtreeIfNeeded()
        let fitted = Double(hostingView.fittingSize.height)
        return fitted > 0 ? fitted : nil
    }

    private func applyVisible(
        placement: SidePanelPlacement,
        relativeTo anchorWindow: NSWindow,
        panel: UsageSidePanel
    ) {
        isPanelVisible = true
        panel.level = anchorWindow.level

        let targetFrame = placement.frame.nsRect
        if panel.frame != targetFrame {
            panel.setFrame(targetFrame, display: true)
            panel.invalidateShadow()
        }

        if panel.parent !== anchorWindow {
            detachPanelFromCurrentParent()
            anchorWindow.addChildWindow(panel, ordered: .above)
        }
        if !panel.isVisible {
            panel.orderFront(nil)
            panel.invalidateShadow()
        }
    }

    private func hidePanel() {
        isPanelVisible = false
        guard let panel else { return }
        detachPanelFromCurrentParent()
        panel.orderOut(nil)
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
                height: UsageSidePanelState.fallbackHeight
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

    private func removeGeometryObservers() {
        for observer in geometryObservers {
            NotificationCenter.default.removeObserver(observer)
        }
        geometryObservers.removeAll()
    }

    private func observeStateIfNeeded() {
        guard !isObservingState else { return }
        isObservingState = true
        registerStateObservation()
    }

    private func registerStateObservation() {
        withObservationTracking {
            _ = popoverLifecycle.isVisible
            _ = settings.usageEnabled
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.registerStateObservation()
                self.sync()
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

private extension SidePanelScreen {
    init(_ screen: NSScreen) {
        self.init(
            frame: ScreenRect(screen.frame),
            visibleFrame: ScreenRect(screen.visibleFrame),
            isMain: screen === NSScreen.main
        )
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
