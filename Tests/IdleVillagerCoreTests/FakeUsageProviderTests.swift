import Foundation
import Testing
@testable import IdleVillagerCore

private struct FakeProviderError: Error, LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

private let baseTime = Date(timeIntervalSince1970: 1_796_889_600) // 2026-12-10T08:00:00Z

struct FakeUsageProviderTests {
    @Test func threeProvidersFullReturnsSortedEntriesAndMostUrgentFiveHour() async {
        let providers = FakeUsageProvider.demoProviders(now: { baseTime })

        let aggregate = await UsageAggregator.collect(from: providers, at: baseTime)

        #expect(aggregate.entries.count == 4) // Claude, agy 3P, agy Gemini, Codex
        #expect(aggregate.entries.map(\.snapshot.provider) == [.claude, .agy, .agy, .codex])
        #expect(aggregate.hasAnyAvailableUsage == true)
        #expect(aggregate.mostUrgentFiveHour?.snapshot.provider == .agy)
        #expect(aggregate.mostUrgentFiveHour?.snapshot.modelGroup == "3P")
        #expect(aggregate.mostUrgentFiveHour?.snapshot.fiveHour?.usedPercent.rounded == 64)
        for provider in providers {
            #expect(await provider.fetchCount == 1)
        }
    }

    @Test func missingOneProviderDoesNotCallDisabledProvider() async {
        let claude = FakeUsageProvider(
            providerID: .claude,
            snapshots: FakeUsageProvider.demoSnapshots(at: baseTime).filter { $0.provider == .claude }
        )
        let agy = FakeUsageProvider(
            providerID: .agy,
            snapshots: FakeUsageProvider.demoSnapshots(at: baseTime).filter { $0.provider == .agy }
        )
        let codex = FakeUsageProvider(
            providerID: .codex,
            snapshots: FakeUsageProvider.demoSnapshots(at: baseTime).filter { $0.provider == .codex }
        )

        let aggregate = await UsageAggregator.collect(
            from: [claude, agy, codex],
            enabledProviders: [.claude, .codex],
            at: baseTime
        )

        #expect(aggregate.entries.map(\.snapshot.provider) == [.claude, .codex])
        #expect(await claude.fetchCount == 1)
        #expect(await agy.fetchCount == 0)
        #expect(await codex.fetchCount == 1)
        #expect(aggregate.mostUrgentFiveHour?.snapshot.provider == .claude)
    }

    @Test func missingTwoProvidersLeavesSingleSourceIntact() async {
        let providers = FakeUsageProvider.demoProviders(now: { baseTime })

        let aggregate = await UsageAggregator.collect(
            from: providers,
            enabledProviders: [.codex],
            at: baseTime
        )

        #expect(aggregate.entries.count == 1)
        #expect(aggregate.entries.first?.snapshot.provider == .codex)
        #expect(aggregate.mostUrgentFiveHour?.snapshot.provider == .codex)
    }

    @Test func allProvidersMissingReturnsEmptyAggregateWithNoUrgentBadge() async {
        let providers = FakeUsageProvider.demoProviders(now: { baseTime })

        let aggregate = await UsageAggregator.collect(
            from: providers,
            enabledProviders: [],
            at: baseTime
        )

        #expect(aggregate.entries.isEmpty)
        #expect(aggregate.hasAnyAvailableUsage == false)
        #expect(aggregate.mostUrgentFiveHour == nil)
        #expect(aggregate.lastUpdatedAt == nil)
        for provider in providers {
            #expect(await provider.fetchCount == 0)
        }
    }

    @Test func allUnknownProducesNoMostUrgentAndPreservesReasons() async {
        let claude = FakeUsageProvider(
            providerID: .claude,
            snapshots: [.unknown(provider: .claude, reason: "No local snapshot", updatedAt: baseTime)]
        )
        let agy = FakeUsageProvider(
            providerID: .agy,
            snapshots: [.unknown(provider: .agy, reason: "Not signed in", updatedAt: baseTime)]
        )
        let codex = FakeUsageProvider(
            providerID: .codex,
            error: FakeProviderError(message: "CLI not found")
        )

        let aggregate = await UsageAggregator.collect(from: [claude, agy, codex], at: baseTime)

        #expect(aggregate.entries.count == 3)
        #expect(aggregate.hasAnyAvailableUsage == false)
        #expect(aggregate.mostUrgentFiveHour == nil)
        #expect(aggregate.lastUpdatedAt == nil)
        #expect(aggregate.entries[0].snapshot.quotaStatus == .unknown(reason: "No local snapshot"))
        #expect(aggregate.entries[1].snapshot.quotaStatus == .unknown(reason: "Not signed in"))
        #expect(aggregate.entries[2].snapshot.quotaStatus == .unavailable(reason: "CLI not found"))
    }

    @Test func remaining100PercentWithoutResetTimeStaysOKAndConvertsToZeroUsed() async throws {
        let used = try #require(UsagePercent.fromRemainingFraction(1.0))
        #expect(used.rounded == 0)

        let agy = FakeUsageProvider(
            providerID: .agy,
            snapshots: [
                UsageSnapshot(
                    provider: .agy,
                    modelGroup: "Gemini",
                    fiveHour: QuotaWindow(usedPercent: used, resetsAt: nil),
                    updatedAt: baseTime,
                    quotaStatus: .ok
                ),
            ]
        )

        let aggregate = await UsageAggregator.collect(from: [agy], at: baseTime)
        let entry = try #require(aggregate.entries.first)
        #expect(entry.isFreshOK == true)
        #expect(entry.snapshot.fiveHour?.usedPercent.rounded == 0)
        #expect(entry.snapshot.fiveHour?.hasResetInfo == false)
        #expect(entry.snapshot.fiveHour?.timeUntilReset(at: baseTime) == nil)
        #expect(entry.snapshot.fiveHour?.isResetPassed(at: baseTime) == false)
    }

    @Test func resetPassedIsDetectedWithoutThrowing() async throws {
        let passedReset = baseTime.addingTimeInterval(-120)
        let claude = FakeUsageProvider(
            providerID: .claude,
            snapshots: [
                UsageSnapshot(
                    provider: .claude,
                    fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 55)!, resetsAt: passedReset),
                    updatedAt: baseTime,
                    quotaStatus: .ok
                ),
            ]
        )

        let aggregate = await UsageAggregator.collect(from: [claude], at: baseTime)
        let window = try #require(aggregate.entries.first?.snapshot.fiveHour)
        #expect(window.isResetPassed(at: baseTime) == true)
        #expect(window.timeUntilReset(at: baseTime) == 0)
    }

    @Test func pollingStalenessMarksOldEntriesStaleAndExcludesFromMostUrgent() async throws {
        let pollingInterval: TimeInterval = 300 // 5 min
        let threshold = UsageAggregator.recommendedStaleThreshold(forPollingInterval: pollingInterval)
        #expect(threshold == 600)

        let staleTime = baseTime.addingTimeInterval(-601)
        let claude = FakeUsageProvider(
            providerID: .claude,
            snapshots: [
                UsageSnapshot(
                    provider: .claude,
                    fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 90)!, resetsAt: baseTime.addingTimeInterval(1800)),
                    updatedAt: staleTime,
                    quotaStatus: .ok
                ),
            ]
        )
        let codex = FakeUsageProvider(
            providerID: .codex,
            snapshots: [
                UsageSnapshot(
                    provider: .codex,
                    fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 20)!, resetsAt: baseTime.addingTimeInterval(3600)),
                    updatedAt: baseTime,
                    quotaStatus: .ok
                ),
            ]
        )

        let aggregate = await UsageAggregator.collect(
            from: [claude, codex],
            at: baseTime,
            staleThreshold: threshold
        )

        let claudeEntry = try #require(aggregate.entries(for: .claude).first)
        let codexEntry = try #require(aggregate.entries(for: .codex).first)
        #expect(claudeEntry.isStale == true)
        #expect(claudeEntry.isFreshOK == false)
        #expect(codexEntry.isStale == false)
        #expect(aggregate.mostUrgentFiveHour?.snapshot.provider == .codex)
    }
}
