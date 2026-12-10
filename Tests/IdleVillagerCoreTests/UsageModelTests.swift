import Foundation
import Testing
import IdleVillagerCore

private let baseNow = Date(timeIntervalSince1970: 1_800_000_000)

private struct StubProviderError: Error, LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

private actor StubUsageProvider: UsageProvider {
    nonisolated let providerID: UsageProviderID
    private let result: Result<[UsageSnapshot], StubProviderError>
    private(set) var fetchCount = 0

    init(providerID: UsageProviderID, snapshots: [UsageSnapshot]) {
        self.providerID = providerID
        self.result = .success(snapshots)
    }

    init(providerID: UsageProviderID, error: StubProviderError) {
        self.providerID = providerID
        self.result = .failure(error)
    }

    func fetchUsage() async throws -> [UsageSnapshot] {
        fetchCount += 1
        return try result.get()
    }
}

struct UsagePercentTests {
    @Test func usedPercentClampsAndRoundsAndRejectsNonFinite() throws {
        #expect(try #require(UsagePercent(used: 0)).used == 0)
        #expect(try #require(UsagePercent(used: 42.4)).rounded == 42)
        #expect(try #require(UsagePercent(used: 42.5)).rounded == 43)
        #expect(try #require(UsagePercent(used: -5)).used == 0)
        #expect(try #require(UsagePercent(used: 120)).used == 100)
        #expect(UsagePercent(used: .nan) == nil)
        #expect(UsagePercent(used: .infinity) == nil)
        #expect(UsagePercent(used: -.infinity) == nil)
    }

    @Test func remainingFractionConvertsToUsedPercent() throws {
        // agy: 1.0 remaining = 0% used; 0.58 remaining = 42% used; 0.0 remaining = 100% used
        #expect(try #require(UsagePercent.fromRemainingFraction(1.0)).rounded == 0)
        #expect(try #require(UsagePercent.fromRemainingFraction(0.58)).rounded == 42)
        #expect(try #require(UsagePercent.fromRemainingFraction(0.0)).rounded == 100)
        // Clamping out-of-range fractions
        #expect(try #require(UsagePercent.fromRemainingFraction(1.2)).used == 0)
        #expect(try #require(UsagePercent.fromRemainingFraction(-0.1)).used == 100)
        #expect(UsagePercent.fromRemainingFraction(.nan) == nil)
        #expect(UsagePercent.fromRemainingFraction(.infinity) == nil)
    }

    @Test func usedFractionConvertsToUsedPercent() throws {
        #expect(try #require(UsagePercent.fromUsedFraction(0.0)).rounded == 0)
        #expect(try #require(UsagePercent.fromUsedFraction(0.73)).rounded == 73)
        #expect(try #require(UsagePercent.fromUsedFraction(1.0)).rounded == 100)
        #expect(try #require(UsagePercent.fromUsedFraction(-0.5)).used == 0)
        #expect(try #require(UsagePercent.fromUsedFraction(1.5)).used == 100)
        #expect(UsagePercent.fromUsedFraction(.nan) == nil)
    }

    @Test func comparableOrdersByUsedValue() throws {
        let low = try #require(UsagePercent(used: 18))
        let high = try #require(UsagePercent(used: 42))
        #expect(low < high)
    }
}

struct QuotaWindowTests {
    @Test func missingResetTimeIsNotAnError() throws {
        // 例如 agy 尚未使用（remaining_fraction == 1.0），不提供 reset_time
        let window = QuotaWindow(
            usedPercent: try #require(UsagePercent.fromRemainingFraction(1.0)),
            resetsAt: nil
        )

        #expect(window.usedPercent.rounded == 0)
        #expect(window.hasResetInfo == false)
        #expect(window.timeUntilReset(at: baseNow) == nil)
        #expect(window.isResetPassed(at: baseNow) == false)
    }

    @Test func futureAndPassedResetTime() throws {
        let futureReset = baseNow.addingTimeInterval(3600)
        let futureWindow = QuotaWindow(
            usedPercent: try #require(UsagePercent(used: 40)),
            resetsAt: futureReset
        )
        #expect(futureWindow.hasResetInfo == true)
        #expect(futureWindow.timeUntilReset(at: baseNow) == 3600)
        #expect(futureWindow.isResetPassed(at: baseNow) == false)

        let pastReset = baseNow.addingTimeInterval(-60)
        let pastWindow = QuotaWindow(
            usedPercent: try #require(UsagePercent(used: 90)),
            resetsAt: pastReset
        )
        #expect(pastWindow.timeUntilReset(at: baseNow) == 0)
        #expect(pastWindow.isResetPassed(at: baseNow) == true)

        let exactWindow = QuotaWindow(
            usedPercent: try #require(UsagePercent(used: 50)),
            resetsAt: baseNow
        )
        #expect(exactWindow.timeUntilReset(at: baseNow) == 0)
        #expect(exactWindow.isResetPassed(at: baseNow) == true)
    }
}

struct TokenUsageAndSnapshotTests {
    @Test func tokenUsageSumsAndClampsNegatives() {
        let a = TokenUsage(inputTokens: 100, outputTokens: 50, cacheCreationTokens: 20, cacheReadTokens: 30)
        let b = TokenUsage(inputTokens: -10, outputTokens: 25, cacheCreationTokens: 0, cacheReadTokens: 5)
        #expect(a.totalTokens == 200)
        #expect(b.inputTokens == 0)
        #expect(b.totalTokens == 30)

        let combined = a + b
        #expect(combined.inputTokens == 100)
        #expect(combined.outputTokens == 75)
        #expect(combined.cacheCreationTokens == 20)
        #expect(combined.cacheReadTokens == 35)
        #expect(combined.totalTokens == 230)
    }

    @Test func snapshotIDAndStatusFactories() {
        let single = UsageSnapshot(provider: .claude, updatedAt: baseNow)
        #expect(single.id == "claude")
        #expect(single.quotaStatus.isOK == true)
        #expect(single.quotaStatus.reason == nil)
        #expect(single.tokenStatus.isOK == true)
        #expect(single.tokenStatus.reason == nil)

        let grouped = UsageSnapshot(provider: .agy, modelGroup: "Gemini", updatedAt: baseNow)
        #expect(grouped.id == "agy:Gemini")

        let blankGroup = UsageSnapshot(provider: .agy, modelGroup: "   ", updatedAt: baseNow)
        #expect(blankGroup.modelGroup == nil)
        #expect(blankGroup.id == "agy")

        let unknown = UsageSnapshot.unknown(
            provider: .claude,
            reason: "本機無額度快照",
            updatedAt: baseNow
        )
        #expect(unknown.quotaStatus == .unknown(reason: "本機無額度快照"))
        #expect(unknown.tokenStatus == .unknown(reason: "本機無額度快照"))
        #expect(unknown.quotaStatus.isOK == false)
        #expect(unknown.tokenStatus.isOK == false)
        #expect(unknown.hasAnyOKStatus == false)
        #expect(unknown.quotaStatus.reason == "本機無額度快照")
        #expect(unknown.fiveHour == nil)
        #expect(unknown.weekly == nil)
        #expect(unknown.todayTokens == nil)

        let unavailable = UsageSnapshot.unavailable(
            provider: .agy,
            reason: "找不到 agy 指令",
            updatedAt: baseNow
        )
        #expect(unavailable.quotaStatus == .unavailable(reason: "找不到 agy 指令"))
        #expect(unavailable.tokenStatus == .unavailable(reason: "找不到 agy 指令"))
        #expect(unavailable.quotaStatus.isOK == false)
        #expect(unavailable.tokenStatus.isOK == false)
        #expect(unavailable.hasAnyOKStatus == false)
    }

    @Test func snapshotCodableRoundTrip() throws {
        let original = UsageSnapshot(
            provider: .claude,
            modelGroup: nil,
            fiveHour: QuotaWindow(
                usedPercent: try #require(UsagePercent(used: 42)),
                resetsAt: baseNow.addingTimeInterval(5160)
            ),
            weekly: QuotaWindow(
                usedPercent: try #require(UsagePercent(used: 18)),
                resetsAt: baseNow.addingTimeInterval(86_400 * 3)
            ),
            todayTokens: TokenUsage(inputTokens: 1200, outputTokens: 300, cacheCreationTokens: 50, cacheReadTokens: 450),
            sessionTokens: ["sess-1": TokenUsage(inputTokens: 500, outputTokens: 100)],
            updatedAt: baseNow,
            quotaStatus: .ok,
            tokenStatus: .ok
        )

        let data = try JSONEncoder().encode(original)
        let decoded = try JSONDecoder().decode(UsageSnapshot.self, from: data)
        #expect(decoded == original)
    }
}

struct UsageAggregatorTests {
    @Test func pollingIntervalClampingAndStaleThreshold() {
        #expect(UsageAggregator.clampedPollingInterval(10) == 60)
        #expect(UsageAggregator.clampedPollingInterval(300) == 300)
        #expect(UsageAggregator.clampedPollingInterval(3600) == 900)
        #expect(UsageAggregator.clampedPollingInterval(.nan) == UsageAggregator.defaultPollingInterval)
        #expect(UsageAggregator.recommendedStaleThreshold(forPollingInterval: 300) == 600)
        #expect(UsageAggregator.recommendedStaleThreshold(forPollingInterval: 60) == 120)
    }

    @Test func stalenessBoundaryMatchesStrictGreaterThan() {
        let updatedAt = baseNow.addingTimeInterval(-600)
        let snapshot = UsageSnapshot(provider: .claude, updatedAt: updatedAt)

        // 剛好等於門檻不算過期
        #expect(UsageAggregator.isStale(snapshot, at: baseNow, staleThreshold: 600) == false)
        // 超過 1 秒即為過期
        #expect(UsageAggregator.isStale(snapshot, at: baseNow.addingTimeInterval(1), staleThreshold: 600) == true)
        // 來源時間略晚於 now 不算過期
        let futureSnapshot = UsageSnapshot(provider: .claude, updatedAt: baseNow.addingTimeInterval(30))
        #expect(UsageAggregator.isStale(futureSnapshot, at: baseNow, staleThreshold: 600) == false)
    }

    @Test func aggregateSortsDeterministicallyAndDeduplicatesByNewest() throws {
        let olderClaude = UsageSnapshot(
            provider: .claude,
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 10))),
            updatedAt: baseNow.addingTimeInterval(-120)
        )
        let newerClaude = UsageSnapshot(
            provider: .claude,
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 42))),
            updatedAt: baseNow.addingTimeInterval(-30)
        )
        let codex = UsageSnapshot(
            provider: .codex,
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 25))),
            updatedAt: baseNow.addingTimeInterval(-60)
        )
        let agyGemini = UsageSnapshot(
            provider: .agy,
            modelGroup: "Gemini",
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent.fromRemainingFraction(0.8))),
            updatedAt: baseNow.addingTimeInterval(-60)
        )
        let agy3P = UsageSnapshot(
            provider: .agy,
            modelGroup: "3P",
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent.fromRemainingFraction(0.5))),
            updatedAt: baseNow.addingTimeInterval(-60)
        )

        let aggregated = UsageAggregator.aggregate(
            snapshots: [codex, agyGemini, olderClaude, agy3P, newerClaude],
            at: baseNow,
            staleThreshold: 600
        )

        #expect(aggregated.entries.map(\.id) == ["claude", "agy:3P", "agy:Gemini", "codex"])
        #expect(aggregated.entries.first?.snapshot.fiveHour?.usedPercent.rounded == 42)
        #expect(aggregated.mostUrgentFiveHour?.id == "agy:3P")
        #expect(aggregated.mostUrgentFiveHour?.snapshot.fiveHour?.usedPercent.rounded == 50)
        #expect(aggregated.lastUpdatedAt == baseNow.addingTimeInterval(-30))
        #expect(aggregated.hasAnyAvailableUsage == true)
        #expect(aggregated.allStale == false)
    }

    @Test func mostUrgentFiveHourSkipsStaleAndUnknownAndBreaksTiesByEarlierReset() throws {
        // 過期的 95% 不可被選為最急（過期不顯示舊數字）
        let staleHigh = UsageSnapshot(
            provider: .claude,
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 95))),
            updatedAt: baseNow.addingTimeInterval(-700)
        )
        // 同樣 60%，較早 reset 者更急
        let agyLaterReset = UsageSnapshot(
            provider: .agy,
            modelGroup: "Gemini",
            fiveHour: QuotaWindow(
                usedPercent: try #require(UsagePercent(used: 60)),
                resetsAt: baseNow.addingTimeInterval(7200)
            ),
            updatedAt: baseNow.addingTimeInterval(-10)
        )
        let codexEarlierReset = UsageSnapshot(
            provider: .codex,
            fiveHour: QuotaWindow(
                usedPercent: try #require(UsagePercent(used: 60)),
                resetsAt: baseNow.addingTimeInterval(1800)
            ),
            updatedAt: baseNow.addingTimeInterval(-10)
        )

        let aggregated = UsageAggregator.aggregate(
            snapshots: [staleHigh, agyLaterReset, codexEarlierReset],
            at: baseNow,
            staleThreshold: 600
        )

        #expect(aggregated.entries(for: .claude).first?.isStale == true)
        #expect(aggregated.mostUrgentFiveHour?.id == "codex")
    }

    @Test func allUnknownOrStaleProducesNilMostUrgentAndNoSessionTokens() {
        let unknown = UsageSnapshot.unknown(provider: .claude, reason: "未登入", updatedAt: baseNow)
        let staleOK = UsageSnapshot(
            provider: .codex,
            todayTokens: TokenUsage(inputTokens: 100),
            sessionTokens: ["sess-1": TokenUsage(inputTokens: 100)],
            updatedAt: baseNow.addingTimeInterval(-900)
        )

        let aggregated = UsageAggregator.aggregate(
            snapshots: [unknown, staleOK],
            at: baseNow,
            staleThreshold: 600
        )

        #expect(aggregated.mostUrgentFiveHour == nil)
        #expect(aggregated.hasAnyAvailableUsage == false)
        #expect(aggregated.sessionTodayTokens(for: "sess-1") == nil)
    }

    @Test func sessionTodayTokensReturnsValueForFreshOKSnapshot() {
        let claude = UsageSnapshot(
            provider: .claude,
            todayTokens: TokenUsage(inputTokens: 500, outputTokens: 200),
            sessionTokens: ["sess-42": TokenUsage(inputTokens: 300, outputTokens: 100)],
            updatedAt: baseNow.addingTimeInterval(-30)
        )

        let aggregated = UsageAggregator.aggregate(snapshots: [claude], at: baseNow, staleThreshold: 600)
        #expect(aggregated.sessionTodayTokens(for: "sess-42")?.totalTokens == 400)
        #expect(aggregated.sessionTodayTokens(for: "missing") == nil)
    }

    @Test func collectIsolatesProviderErrorsAndSkipsDisabledProviders() async throws {
        let claudeProvider = StubUsageProvider(
            providerID: .claude,
            snapshots: [
                UsageSnapshot(
                    provider: .claude,
                    fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 35))),
                    updatedAt: baseNow
                ),
            ]
        )
        let failingAgyProvider = StubUsageProvider(
            providerID: .agy,
            error: StubProviderError(message: "agy 逾時")
        )
        let disabledCodexProvider = StubUsageProvider(
            providerID: .codex,
            snapshots: [
                UsageSnapshot(
                    provider: .codex,
                    fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 99))),
                    updatedAt: baseNow
                ),
            ]
        )

        let aggregated = await UsageAggregator.collect(
            from: [claudeProvider, failingAgyProvider, disabledCodexProvider],
            enabledProviders: [.claude, .agy],
            at: baseNow,
            staleThreshold: 600
        )

        #expect(await claudeProvider.fetchCount == 1)
        #expect(await failingAgyProvider.fetchCount == 1)
        #expect(await disabledCodexProvider.fetchCount == 0)

        #expect(aggregated.entries.map(\.id) == ["claude", "agy"])
        #expect(aggregated.entries(for: .claude).first?.snapshot.quotaStatus == .ok)
        #expect(aggregated.entries(for: .agy).first?.snapshot.quotaStatus == .unavailable(reason: "agy 逾時"))
        #expect(aggregated.entries(for: .agy).first?.snapshot.tokenStatus == .unavailable(reason: "agy 逾時"))
        #expect(aggregated.mostUrgentFiveHour?.id == "claude")
    }

    @Test func collectTurnsEmptyProviderResponseIntoUnknown() async {
        let emptyProvider = StubUsageProvider(providerID: .codex, snapshots: [])

        let aggregated = await UsageAggregator.collect(
            from: [emptyProvider],
            enabledProviders: [.codex],
            at: baseNow
        )

        #expect(aggregated.entries.count == 1)
        let entry = aggregated.entries[0]
        #expect(entry.snapshot.provider == .codex)
        #expect(entry.snapshot.quotaStatus.isOK == false)
        #expect(entry.snapshot.tokenStatus.isOK == false)
        if case .unknown = entry.snapshot.quotaStatus {
            // expected
        } else {
            Issue.record("Expected .unknown quotaStatus when provider returns empty array")
        }
    }

    @Test func quotaUnknownWithValidTokensPreservesTokensAndExcludesFromMostUrgentFiveHour() throws {
        let tokenOnlyClaude = UsageSnapshot(
            provider: .claude,
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 95))),
            weekly: nil,
            todayTokens: TokenUsage(inputTokens: 10_000, outputTokens: 2_500),
            sessionTokens: ["sess-claude": TokenUsage(inputTokens: 4_000, outputTokens: 1_000)],
            updatedAt: baseNow,
            quotaStatus: .unknown(reason: ClaudeUsageParser.missingQuotaReason),
            tokenStatus: .ok
        )
        let quotaOnlyAgy = UsageSnapshot(
            provider: .agy,
            modelGroup: AgyModelGroup.gemini,
            fiveHour: QuotaWindow(usedPercent: try #require(UsagePercent(used: 30))),
            updatedAt: baseNow,
            quotaStatus: .ok,
            tokenStatus: .unavailable(reason: AgyUsageReason.tokensNotSupported)
        )

        let aggregated = UsageAggregator.aggregate(
            snapshots: [tokenOnlyClaude, quotaOnlyAgy],
            at: baseNow
        )

        let claudeEntry = try #require(aggregated.entries(for: .claude).first)
        #expect(claudeEntry.isFreshQuotaOK == false)
        #expect(claudeEntry.isFreshTokenOK == true)
        #expect(claudeEntry.isFreshOK == true)

        #expect(aggregated.hasAnyAvailableUsage == true)
        #expect(aggregated.lastUpdatedAt == baseNow)
        #expect(aggregated.sessionTodayTokens(for: "sess-claude")?.totalTokens == 5_000)
        // mostUrgentFiveHour must ignore entries whose quotaStatus is not .ok
        #expect(aggregated.mostUrgentFiveHour?.id == "agy:Gemini")
    }
}
