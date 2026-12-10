import Foundation

/// 記憶體內的 `UsageProvider`，供單元測試與開發／預覽模式共用（與 `FakeHerdrAdapter` 同模式）。
///
/// 不接觸真實 CLI subprocess、本機 JSONL 或任何憑證檔案。
public actor FakeUsageProvider: UsageProvider {
    public nonisolated let providerID: UsageProviderID

    private var snapshots: [UsageSnapshot]
    private var snapshotBuilder: (@Sendable () -> [UsageSnapshot])?
    private var fetchError: (any Error & Sendable)?
    public private(set) var fetchCount: Int = 0

    /// 以固定快照陣列或錯誤建立假 Provider，供單元測試使用。
    public init(
        providerID: UsageProviderID,
        snapshots: [UsageSnapshot] = [],
        error: (any Error & Sendable)? = nil
    ) {
        self.providerID = providerID
        self.snapshots = snapshots
        self.snapshotBuilder = nil
        self.fetchError = error
    }

    /// 以動態產生器建立假 Provider，每次輪詢都能產生最新的時間戳記，適合開發與預覽模式。
    public init(
        providerID: UsageProviderID,
        snapshotBuilder: @escaping @Sendable () -> [UsageSnapshot]
    ) {
        self.providerID = providerID
        self.snapshots = []
        self.snapshotBuilder = snapshotBuilder
        self.fetchError = nil
    }

    public func fetchUsage() async throws -> [UsageSnapshot] {
        fetchCount += 1
        if let fetchError {
            throw fetchError
        }
        if let snapshotBuilder {
            return snapshotBuilder()
        }
        return snapshots
    }

    /// 更新之後 `fetchUsage()` 回傳的固定快照，並清除動態產生器。
    public func setSnapshots(_ snapshots: [UsageSnapshot]) {
        self.snapshotBuilder = nil
        self.snapshots = snapshots
    }

    /// 設定 `fetchUsage()` 要拋出的錯誤；傳入 nil 恢復正常回傳。
    public func setError(_ error: (any Error & Sendable)?) {
        self.fetchError = error
    }

    /// 建立涵蓋三個來源（Claude Code、agy 多模型群組、Codex）的示範快照。
    public static func demoSnapshots(at now: Date = Date()) -> [UsageSnapshot] {
        [
            UsageSnapshot(
                provider: .claude,
                fiveHour: QuotaWindow(
                    usedPercent: UsagePercent(used: 42)!,
                    resetsAt: now.addingTimeInterval(5_160) // 1h26m
                ),
                weekly: QuotaWindow(
                    usedPercent: UsagePercent(used: 18)!,
                    resetsAt: now.addingTimeInterval(4 * 86_400)
                ),
                todayTokens: TokenUsage(
                    inputTokens: 78_000,
                    outputTokens: 21_500,
                    cacheCreationTokens: 5_000,
                    cacheReadTokens: 20_000
                ),
                updatedAt: now,
                quotaStatus: .ok,
                tokenStatus: .ok
            ),
            UsageSnapshot(
                provider: .agy,
                modelGroup: "Gemini",
                fiveHour: QuotaWindow(
                    usedPercent: UsagePercent.fromRemainingFraction(0.85)!,
                    resetsAt: now.addingTimeInterval(11_400) // 3h10m
                ),
                weekly: QuotaWindow(
                    usedPercent: UsagePercent.fromRemainingFraction(0.92)!,
                    resetsAt: now.addingTimeInterval(3 * 86_400)
                ),
                updatedAt: now,
                quotaStatus: .ok,
                tokenStatus: .unavailable(reason: AgyUsageReason.tokensNotSupported)
            ),
            UsageSnapshot(
                provider: .agy,
                modelGroup: "3P",
                fiveHour: QuotaWindow(
                    usedPercent: UsagePercent.fromRemainingFraction(0.36)!,
                    resetsAt: now.addingTimeInterval(7_500) // 2h05m
                ),
                weekly: QuotaWindow(
                    usedPercent: UsagePercent.fromRemainingFraction(0.69)!,
                    resetsAt: now.addingTimeInterval(3 * 86_400)
                ),
                updatedAt: now,
                quotaStatus: .ok,
                tokenStatus: .unavailable(reason: AgyUsageReason.tokensNotSupported)
            ),
            UsageSnapshot(
                provider: .codex,
                fiveHour: QuotaWindow(
                    usedPercent: UsagePercent(used: 28)!,
                    resetsAt: now.addingTimeInterval(15_120) // 4h12m
                ),
                weekly: QuotaWindow(
                    usedPercent: UsagePercent(used: 12)!,
                    resetsAt: now.addingTimeInterval(5 * 86_400)
                ),
                todayTokens: TokenUsage(
                    inputTokens: 41_200,
                    outputTokens: 17_000
                ),
                updatedAt: now,
                quotaStatus: .ok,
                tokenStatus: .ok
            ),
        ]
    }

    /// 建立三個來源的示範 `FakeUsageProvider`，每次輪詢會以當下時間產生新鮮快照。
    public static func demoProviders(now: @escaping @Sendable () -> Date = Date.init) -> [FakeUsageProvider] {
        UsageProviderID.allCases.map { providerID in
            FakeUsageProvider(providerID: providerID) {
                let timestamp = now()
                return demoSnapshots(at: timestamp).filter { $0.provider == providerID }
            }
        }
    }
}
