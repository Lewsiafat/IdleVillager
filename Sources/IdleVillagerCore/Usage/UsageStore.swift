import Foundation
import Observation

/// Core 層的用量輪詢排程器與狀態容器。
///
/// 依照 `AppSettings` 的用量總開關、各來源開關與更新間隔（預設 5 分鐘，允許 1–15 分鐘），
/// 定期透過 `UsageAggregator.collect` 收集用量快照；任一相關設定變更時立即重新排程並更新。
///
/// 不變量：
/// - 同一時間最多只會有一個 `UsageAggregator.collect` 在執行（單飛序列化）；被取消或世代過時的結果絕不寫入 `snapshot`。
/// - 呼叫 `stop()` 後即解除設定監聽與所有背景任務，後續設定變更不會讓輪詢復活。
/// - `refreshStaleness()` 只有在過期狀態或其他可見內容真的改變時才更新 `snapshot`，避免無意義重繪。
/// - 切換 `settings.language` 不觸發重新收集；原因文字由呈現層依結構化 `UsageStatusReason` 即時轉換。
@MainActor
@Observable
public final class UsageStore {
    public private(set) var snapshot: UsageAggregateSnapshot

    @ObservationIgnored private let providerFactory: (Set<UsageProviderID>) -> [any UsageProvider]
    @ObservationIgnored private var cachedProviders: [UsageProviderID: any UsageProvider] = [:]
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let statusLineManager: ClaudeStatusLineManager?
    @ObservationIgnored private let clock: any UsageClock
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var statusLineObservationTask: Task<Void, Never>?
    @ObservationIgnored private var activeRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var isRunning = false
    @ObservationIgnored private var runGeneration: UInt64 = 0
    @ObservationIgnored private var refreshGeneration: UInt64 = 0

    public init(
        providerFactory: @escaping (Set<UsageProviderID>) -> [any UsageProvider],
        settings: AppSettings,
        statusLineManager: ClaudeStatusLineManager? = nil,
        clock: any UsageClock = SystemUsageClock()
    ) {
        self.providerFactory = providerFactory
        self.settings = settings
        self.statusLineManager = statusLineManager
        self.clock = clock
        self.snapshot = UsageAggregateSnapshot(
            entries: [],
            evaluatedAt: clock.now,
            lastUpdatedAt: nil,
            mostUrgentFiveHour: nil
        )
    }

    public convenience init(
        providers: [any UsageProvider],
        settings: AppSettings,
        statusLineManager: ClaudeStatusLineManager? = nil,
        clock: any UsageClock = SystemUsageClock()
    ) {
        self.init(
            providerFactory: { enabled in
                providers.filter { enabled.contains($0.providerID) }
            },
            settings: settings,
            statusLineManager: statusLineManager,
            clock: clock
        )
    }

    /// 啟動背景輪詢、設定變更監聽與 statusline 事件訂閱。重複呼叫為冪等。
    public func start() {
        guard !isRunning else { return }
        isRunning = true
        runGeneration &+= 1
        let generation = runGeneration
        registerSettingsObservation(generation: generation)
        observeStatusLineChanges(generation: generation)
        restartPolling(generation: generation)
    }

    /// 停止背景輪詢、解除設定監聽與 statusline 訂閱，並取消進行中的刷新。
    public func stop() {
        isRunning = false
        runGeneration &+= 1
        refreshGeneration &+= 1
        pollingTask?.cancel()
        pollingTask = nil
        statusLineObservationTask?.cancel()
        statusLineObservationTask = nil
        activeRefreshTask?.cancel()
        activeRefreshTask = nil
    }

    /// 立即向所有已啟用的來源收集一次用量。
    ///
    /// 若已有前一次刷新正在進行，會先取消並等待其結束，確保同一時間只有一個收集在執行，
    /// 且被取消或過時的結果不會覆蓋較新的快照。
    public func refreshNow() async {
        refreshGeneration &+= 1
        let generation = refreshGeneration
        let previousTask = activeRefreshTask
        previousTask?.cancel()

        let task = Task { @MainActor [weak self] in
            await previousTask?.value
            guard let self, !Task.isCancelled, self.refreshGeneration == generation else { return }
            await self.performRefresh(generation: generation)
        }
        activeRefreshTask = task
        await task.value
        if refreshGeneration == generation {
            activeRefreshTask = nil
        }
    }

    /// 依當下時間重新評估既有快照的過期狀態，不需要重新呼叫 Provider。
    ///
    /// 只有在可見內容（項目過期狀態、最後更新時間或最急 5 小時摘要）真的改變時才更新 `snapshot`，
    /// 避免無變動時觸發 `@Observable` 重繪。
    public func refreshStaleness() {
        guard !snapshot.entries.isEmpty else { return }
        let timestamp = clock.now
        let staleThreshold = UsageAggregator.recommendedStaleThreshold(
            forPollingInterval: settings.usagePollingInterval
        )
        let updated = UsageAggregator.aggregate(
            snapshots: snapshot.entries.map(\.snapshot),
            at: timestamp,
            staleThreshold: staleThreshold
        )
        guard updated.entries != snapshot.entries
            || updated.lastUpdatedAt != snapshot.lastUpdatedAt
            || updated.mostUrgentFiveHour != snapshot.mostUrgentFiveHour
        else {
            return
        }
        snapshot = updated
    }

    private func performRefresh(generation: UInt64) async {
        let timestamp = clock.now
        let enabled = settings.enabledUsageProviders
        guard !enabled.isEmpty else {
            cachedProviders.removeAll()
            guard !Task.isCancelled, refreshGeneration == generation else { return }
            snapshot = UsageAggregateSnapshot(
                entries: [],
                evaluatedAt: timestamp,
                lastUpdatedAt: nil,
                mostUrgentFiveHour: nil
            )
            return
        }

        let activeProviders = resolveActiveProviders(for: enabled)
        let staleThreshold = UsageAggregator.recommendedStaleThreshold(
            forPollingInterval: settings.usagePollingInterval
        )
        let updated = await UsageAggregator.collect(
            from: activeProviders,
            enabledProviders: enabled,
            at: timestamp,
            staleThreshold: staleThreshold
        )
        guard !Task.isCancelled, refreshGeneration == generation else { return }
        snapshot = updated
    }

    private func restartPolling(generation: UInt64) {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while let self, !Task.isCancelled, self.isRunning, self.runGeneration == generation {
                await self.refreshNow()
                guard !Task.isCancelled, self.isRunning, self.runGeneration == generation else { break }
                let interval = self.settings.usagePollingInterval
                do {
                    try await self.clock.sleep(for: interval)
                } catch {
                    break
                }
            }
        }
    }

    private func observeStatusLineChanges(generation: UInt64) {
        statusLineObservationTask?.cancel()
        guard let statusLineManager else {
            statusLineObservationTask = nil
            return
        }
        statusLineObservationTask = Task { [weak self] in
            for await _ in await statusLineManager.statusChanges() {
                guard let self, !Task.isCancelled, self.isRunning, self.runGeneration == generation else { break }
                await self.refreshNow()
            }
        }
    }

    private func resolveActiveProviders(for enabled: Set<UsageProviderID>) -> [any UsageProvider] {
        for id in cachedProviders.keys where !enabled.contains(id) {
            cachedProviders.removeValue(forKey: id)
        }
        let missing = enabled.subtracting(cachedProviders.keys)
        if !missing.isEmpty {
            for provider in providerFactory(missing) {
                cachedProviders[provider.providerID] = provider
            }
        }
        return UsageProviderID.allCases
            .filter { enabled.contains($0) }
            .compactMap { cachedProviders[$0] }
    }

    private func registerSettingsObservation(generation: UInt64) {
        withObservationTracking {
            _ = settings.usageEnabled
            _ = settings.usageClaudeEnabled
            _ = settings.usageAgyEnabled
            _ = settings.usageCodexEnabled
            _ = settings.usagePollingIntervalMinutes
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.isRunning, self.runGeneration == generation else { return }
                self.registerSettingsObservation(generation: generation)
                self.restartPolling(generation: generation)
            }
        }
    }
}
