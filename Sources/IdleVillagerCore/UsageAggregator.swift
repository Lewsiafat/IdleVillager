import Foundation

/// 經過 Core 過期判定後的單一用量項目。
public struct UsageEntry: Hashable, Sendable, Identifiable {
    /// 原始用量快照。
    public var snapshot: UsageSnapshot
    /// 資料是否已過期（自 `snapshot.updatedAt` 起超過 `staleThreshold`）。
    public var isStale: Bool

    public var id: String { snapshot.id }

    public init(snapshot: UsageSnapshot, isStale: Bool) {
        self.snapshot = snapshot
        self.isStale = isStale
    }

    /// 此項目的額度百分比是否有效且未過期（`quotaStatus` 為 `.ok` 且未過期）。
    public var isFreshQuotaOK: Bool {
        snapshot.quotaStatus.isOK && !isStale
    }

    /// 此項目的 token 統計是否有效且未過期（`tokenStatus` 為 `.ok` 且未過期）。
    public var isFreshTokenOK: Bool {
        snapshot.tokenStatus.isOK && !isStale
    }

    /// 此項目是否至少有一部分（額度百分比或 token 統計）為 `.ok` 且未過期。
    public var isFreshOK: Bool {
        snapshot.hasAnyOKStatus && !isStale
    }
}

/// Core 彙整所有已啟用來源後的純值用量快照。畫面層只渲染此結構，不自行推論百分比或過期狀態。
public struct UsageAggregateSnapshot: Hashable, Sendable {
    /// 依來源固定順序（Claude Code、agy、Codex）與模型群組名稱排序的項目清單。
    public var entries: [UsageEntry]
    /// 進行彙整與過期判定的當下時間。
    public var evaluatedAt: Date
    /// 所有 `.ok` 項目中最近一次的 `updatedAt`；若無任何 `.ok` 項目則為 nil。
    public var lastUpdatedAt: Date?
    /// 非過期且狀態為 `.ok` 的項目中，5 小時已用 % 最高者（供選單列摘要使用）；若全為 Unknown／過期／無 5h 窗口則為 nil。
    public var mostUrgentFiveHour: UsageEntry?

    public init(
        entries: [UsageEntry],
        evaluatedAt: Date,
        lastUpdatedAt: Date?,
        mostUrgentFiveHour: UsageEntry?
    ) {
        self.entries = entries
        self.evaluatedAt = evaluatedAt
        self.lastUpdatedAt = lastUpdatedAt
        self.mostUrgentFiveHour = mostUrgentFiveHour
    }

    /// 是否至少有一筆未過期且狀態為 `.ok` 的用量資料。
    public var hasAnyAvailableUsage: Bool {
        entries.contains(where: \.isFreshOK)
    }

    /// 所有項目是否皆已過期（空清單時為 false）。
    public var allStale: Bool {
        !entries.isEmpty && entries.allSatisfy(\.isStale)
    }

    /// 取得指定來源的所有項目。
    public func entries(for provider: UsageProviderID) -> [UsageEntry] {
        entries.filter { $0.snapshot.provider == provider }
    }

    /// 查詢指定 Session ID 的今日 token 統計（僅從未過期且 `tokenStatus` 為 `.ok` 的項目中尋找）。
    public func sessionTodayTokens(for sessionID: String) -> TokenUsage? {
        for entry in entries where entry.isFreshTokenOK {
            if let tokens = entry.snapshot.sessionTokens[sessionID] {
                return tokens
            }
        }
        return nil
    }
}

/// Core 的用量彙整與過期判定純函式集合。
///
/// Core 不執行排程輪詢、subprocess 或檔案 I/O；只負責合併各來源快照、判定過期、
/// 選出最急的 5 小時窗口，以及在呼叫多個 `UsageProvider` 時隔離個別來源的錯誤。
public enum UsageAggregator {
    /// 預設輪詢間隔：5 分鐘（300 秒）。
    public static let defaultPollingInterval: TimeInterval = 300
    /// 最短允許輪詢間隔：1 分鐘（60 秒）。
    public static let minPollingInterval: TimeInterval = 60
    /// 最長允許輪詢間隔：15 分鐘（900 秒）。
    public static let maxPollingInterval: TimeInterval = 900
    /// 預設過期門檻：10 分鐘（600 秒，為預設輪詢間隔的 2 倍）。
    public static let defaultStaleThreshold: TimeInterval = 600

    /// 將輪詢間隔裁切到允許範圍（1–15 分鐘）。
    public static func clampedPollingInterval(_ interval: TimeInterval) -> TimeInterval {
        guard interval.isFinite else { return defaultPollingInterval }
        return min(max(interval, minPollingInterval), maxPollingInterval)
    }

    /// 依輪詢間隔計算建議的過期門檻（輪詢間隔的 2 倍，最低 60 秒）。
    public static func recommendedStaleThreshold(forPollingInterval interval: TimeInterval) -> TimeInterval {
        let clamped = clampedPollingInterval(interval)
        return max(clamped * 2, minPollingInterval)
    }

    /// 判定單一快照在指定時間點是否已過期。
    ///
    /// 沿用 `SessionStore` 的 `isStale` 語意：`now` 與 `snapshot.updatedAt` 的間隔嚴格大於 `staleThreshold` 時為過期。
    public static func isStale(
        _ snapshot: UsageSnapshot,
        at now: Date,
        staleThreshold: TimeInterval = defaultStaleThreshold
    ) -> Bool {
        now.timeIntervalSince(snapshot.updatedAt) > staleThreshold
    }

    /// 將多筆快照去重、判定過期、排序並選出最急的 5 小時窗口。
    ///
    /// 若出現相同 `id` 的多筆快照，保留 `updatedAt` 較新者。
    public static func aggregate(
        snapshots: [UsageSnapshot],
        at now: Date,
        staleThreshold: TimeInterval = defaultStaleThreshold
    ) -> UsageAggregateSnapshot {
        var latestByID: [String: UsageSnapshot] = [:]
        for snapshot in snapshots {
            if let existing = latestByID[snapshot.id] {
                if snapshot.updatedAt >= existing.updatedAt {
                    latestByID[snapshot.id] = snapshot
                }
            } else {
                latestByID[snapshot.id] = snapshot
            }
        }

        let sortedSnapshots = latestByID.values.sorted { lhs, rhs in
            if lhs.provider.displayOrder != rhs.provider.displayOrder {
                return lhs.provider.displayOrder < rhs.provider.displayOrder
            }
            let lhsGroup = lhs.modelGroup ?? ""
            let rhsGroup = rhs.modelGroup ?? ""
            if lhsGroup != rhsGroup {
                return lhsGroup.localizedStandardCompare(rhsGroup) == .orderedAscending
            }
            return lhs.id < rhs.id
        }

        let entries = sortedSnapshots.map { snapshot in
            UsageEntry(
                snapshot: snapshot,
                isStale: isStale(snapshot, at: now, staleThreshold: staleThreshold)
            )
        }

        let lastUpdatedAt = entries
            .filter { $0.snapshot.hasAnyOKStatus }
            .map(\.snapshot.updatedAt)
            .max()

        let mostUrgentFiveHour = selectMostUrgentFiveHour(from: entries)

        return UsageAggregateSnapshot(
            entries: entries,
            evaluatedAt: now,
            lastUpdatedAt: lastUpdatedAt,
            mostUrgentFiveHour: mostUrgentFiveHour
        )
    }

    /// 並行向所有已啟用的 `UsageProvider` 讀取用量並彙整。
    ///
    /// - 未在 `enabledProviders` 中的 Provider 不會被呼叫，也不會出現在結果中。
    /// - 任一 Provider 拋出錯誤時，只會為該 Provider 產生一筆 `.unavailable` 快照，不影響其他 Provider。
    /// - 若已啟用的 Provider 回傳空陣列，會補上一筆 `.unknown` 快照。
    public static func collect(
        from providers: [any UsageProvider],
        enabledProviders: Set<UsageProviderID> = Set(UsageProviderID.allCases),
        at now: Date,
        staleThreshold: TimeInterval = defaultStaleThreshold
    ) async -> UsageAggregateSnapshot {
        let activeProviders = providers.filter { enabledProviders.contains($0.providerID) }

        let collected: [UsageSnapshot] = await withTaskGroup(of: [UsageSnapshot].self) { group in
            for provider in activeProviders {
                group.addTask {
                    do {
                        let snapshots = try await provider.fetchUsage()
                        if snapshots.isEmpty {
                            return [
                                UsageSnapshot.unknown(
                                    provider: provider.providerID,
                                    reason: L10n.text(.usageReasonNoDataReturned),
                                    updatedAt: now
                                ),
                            ]
                        }
                        return snapshots
                    } catch {
                        return [
                            UsageSnapshot.unavailable(
                                provider: provider.providerID,
                                reason: error.localizedDescription,
                                updatedAt: now
                            ),
                        ]
                    }
                }
            }

            var all: [UsageSnapshot] = []
            for await batch in group {
                all.append(contentsOf: batch)
            }
            return all
        }

        return aggregate(snapshots: collected, at: now, staleThreshold: staleThreshold)
    }

    /// 從未過期且額度百分比狀態（`quotaStatus`）為 `.ok`、具備 5 小時窗口的項目中，選出已用 % 最高者。
    ///
    /// 同分時優先選擇較早重置（較急）者；若兩者重置時間相同或皆無重置時間，依既有的確定排序決定。
    private static func selectMostUrgentFiveHour(from entries: [UsageEntry]) -> UsageEntry? {
        var best: UsageEntry?
        for entry in entries {
            guard entry.isFreshQuotaOK, let candidateFiveHour = entry.snapshot.fiveHour else { continue }
            guard let currentBest = best, let currentFiveHour = currentBest.snapshot.fiveHour else {
                best = entry
                continue
            }
            if candidateFiveHour.usedPercent > currentFiveHour.usedPercent {
                best = entry
            } else if candidateFiveHour.usedPercent == currentFiveHour.usedPercent {
                switch (candidateFiveHour.resetsAt, currentFiveHour.resetsAt) {
                case let (candidateReset?, currentReset?) where candidateReset < currentReset:
                    best = entry
                case (.some, .none):
                    best = entry
                default:
                    break
                }
            }
        }
        return best
    }
}
