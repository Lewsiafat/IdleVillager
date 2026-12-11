import Foundation
import Observation
import IdleVillagerCore

/// App 層的用量輪詢排程器與狀態容器。
///
/// 依照 `AppSettings` 的用量總開關、各來源開關與更新間隔（預設 5 分鐘，允許 1–15 分鐘），
/// 定期透過 `UsageAggregator.collect` 收集用量快照；任一相關設定變更時立即重新排程並更新。
@MainActor
@Observable
final class UsageStore {
    private(set) var snapshot: UsageAggregateSnapshot

    @ObservationIgnored private let providerFactory: (Set<UsageProviderID>) -> [any UsageProvider]
    @ObservationIgnored private var cachedProviders: [UsageProviderID: any UsageProvider] = [:]
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let statusLineManager: ClaudeStatusLineManager?
    @ObservationIgnored private let now: @Sendable () -> Date
    @ObservationIgnored private var pollingTask: Task<Void, Never>?
    @ObservationIgnored private var statusLineObservationTask: Task<Void, Never>?
    @ObservationIgnored private var isObservingSettings = false

    init(
        providerFactory: @escaping (Set<UsageProviderID>) -> [any UsageProvider],
        settings: AppSettings,
        statusLineManager: ClaudeStatusLineManager? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.providerFactory = providerFactory
        self.settings = settings
        self.statusLineManager = statusLineManager
        self.now = now
        self.snapshot = UsageAggregateSnapshot(
            entries: [],
            evaluatedAt: now(),
            lastUpdatedAt: nil,
            mostUrgentFiveHour: nil
        )
    }

    convenience init(
        providers: [any UsageProvider],
        settings: AppSettings,
        statusLineManager: ClaudeStatusLineManager? = nil,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.init(
            providerFactory: { enabled in
                providers.filter { enabled.contains($0.providerID) }
            },
            settings: settings,
            statusLineManager: statusLineManager,
            now: now
        )
    }

    /// 啟動背景輪詢與設定變更監聽。
    func start() {
        observeSettingsIfNeeded()
        observeStatusLineChangesIfNeeded()
        restartPolling()
    }

    /// 停止背景輪詢。
    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        statusLineObservationTask?.cancel()
        statusLineObservationTask = nil
    }

    /// 立即向所有已啟用的來源收集一次用量。
    func refreshNow() async {
        let timestamp = now()
        let enabled = settings.enabledUsageProviders
        guard !enabled.isEmpty else {
            cachedProviders.removeAll()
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
        snapshot = await UsageAggregator.collect(
            from: activeProviders,
            enabledProviders: enabled,
            at: timestamp,
            staleThreshold: staleThreshold
        )
    }

    /// 依當下時間重新評估既有快照的過期狀態，不需要重新呼叫 Provider。
    func refreshStaleness() {
        guard !snapshot.entries.isEmpty else { return }
        let timestamp = now()
        let staleThreshold = UsageAggregator.recommendedStaleThreshold(
            forPollingInterval: settings.usagePollingInterval
        )
        snapshot = UsageAggregator.aggregate(
            snapshots: snapshot.entries.map(\.snapshot),
            at: timestamp,
            staleThreshold: staleThreshold
        )
    }

    private func restartPolling() {
        pollingTask?.cancel()
        pollingTask = Task { [weak self] in
            while let self, !Task.isCancelled {
                await self.refreshNow()
                let interval = self.settings.usagePollingInterval
                do {
                    try await Task.sleep(for: .seconds(interval))
                } catch {
                    break
                }
            }
        }
    }

    private func observeSettingsIfNeeded() {
        guard !isObservingSettings else { return }
        isObservingSettings = true
        registerSettingsObservation()
    }

    private func observeStatusLineChangesIfNeeded() {
        guard statusLineObservationTask == nil, let statusLineManager else { return }
        statusLineObservationTask = Task { [weak self] in
            for await _ in await statusLineManager.statusChanges() {
                guard !Task.isCancelled else { break }
                await self?.refreshNow()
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

    private func registerSettingsObservation() {
        withObservationTracking {
            _ = settings.usageEnabled
            _ = settings.usageClaudeEnabled
            _ = settings.usageAgyEnabled
            _ = settings.usageCodexEnabled
            _ = settings.usagePollingIntervalMinutes
            _ = settings.language
        } onChange: { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.registerSettingsObservation()
                self.restartPolling()
            }
        }
    }
}
