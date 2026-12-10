import Foundation
import Testing
@testable import IdleVillagerCore

private let referenceNow = Date(timeIntervalSince1970: 1_796_889_600) // 2026-12-10T08:00:00Z
private let utcTimeZone = TimeZone(secondsFromGMT: 0)!

private func loadEnglishStrings() throws -> LocalizedStrings {
    let url = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent("Sources/IdleVillagerCore/Resources/en.lproj/Localizable.strings")
    let data = try Data(contentsOf: url)
    let table = try #require(LocalizedStrings.parseStringsFile(data))
    return LocalizedStrings(language: .english, table: table)
}

private func connectedStoreSnapshot() -> StoreSnapshot {
    let session = AgentSession(
        workspaceID: WorkspaceID("ws-1"),
        workspaceName: "Main",
        tabID: TabID("tab-1"),
        tabName: "Dev",
        paneID: PaneID("pane-1"),
        paneLabel: "Pane 1",
        agentSessionID: AgentSessionID("s-1"),
        agentKind: "claude",
        displayName: "Claude Code",
        rawState: "working",
        updatedAt: referenceNow,
        stateSource: .explicitEvent
    )
    let result = StoreSnapshot.normalizedEntries(from: [session]) { _ in false }
    return StoreSnapshot(
        connectionState: .connected,
        sourceDescription: "Herdr",
        lastUpdatedAt: referenceNow,
        sessions: result.sessions,
        counts: result.counts
    )
}

struct UsageFormattingTests {
    @Test func compactCountdownFormatsMinutesHoursAndDays() {
        #expect(UsageFormatting.compactCountdown(30) == "<1m")
        #expect(UsageFormatting.compactCountdown(60) == "1m")
        #expect(UsageFormatting.compactCountdown(45 * 60) == "45m")
        #expect(UsageFormatting.compactCountdown(5_160) == "1h26m")
        #expect(UsageFormatting.compactCountdown(7_200) == "2h")
        #expect(UsageFormatting.compactCountdown(2 * 86_400 + 5 * 3_600) == "2d5h")
    }

    @Test func tokenCountFormatsCompactUnits() {
        #expect(UsageFormatting.tokenCount(0) == "0")
        #expect(UsageFormatting.tokenCount(850) == "850")
        #expect(UsageFormatting.tokenCount(12_000) == "12K")
        #expect(UsageFormatting.tokenCount(124_500) == "124.5K")
        #expect(UsageFormatting.tokenCount(1_250_000) == "1.25M")
        #expect(UsageFormatting.tokenCount(2_000_000) == "2M")
    }

    @Test func resetDateFormatsForChineseAndEnglish() {
        let dec14 = referenceNow.addingTimeInterval(4 * 86_400) // 2026-12-14T08:00:00Z
        #expect(UsageFormatting.resetDateText(dec14, language: .traditionalChinese, timeZone: utcTimeZone) == "12/14")
        #expect(UsageFormatting.resetDateText(dec14, language: .english, timeZone: utcTimeZone) == "Dec 14")
    }

    @Test func spokenCountdownMatchesLanguage() throws {
        #expect(UsageFormatting.spokenCountdown(5_160) == "1 小時 26 分鐘")
        #expect(UsageFormatting.spokenCountdown(30) == "不到 1 分鐘")

        let english = try loadEnglishStrings()
        let enText = L10n.withStrings(english) {
            UsageFormatting.spokenCountdown(5_160)
        }
        #expect(enText == "1 hour 26 minutes")
    }
}

struct UsageSectionModelTests {
    @Test func fullThreeProvidersRenderAllRowsWithMetricsResetAndTokens() throws {
        let aggregate = UsageAggregator.aggregate(
            snapshots: FakeUsageProvider.demoSnapshots(at: referenceNow),
            at: referenceNow
        )

        let model = UsageSectionModel(snapshot: aggregate, now: referenceNow, timeZone: utcTimeZone)

        #expect(model.isVisible == true)
        #expect(model.emptyStateText == nil)
        #expect(model.rows.count == 4)

        let claudeRow = try #require(model.rows.first)
        #expect(claudeRow.title == "Claude Code")
        #expect(claudeRow.primaryText == "5h 42% · 週 18%")
        #expect(claudeRow.resetText == "5h 重置 1h26m · 週重置 12/14")
        #expect(claudeRow.todayTokensText == "今日：124.5K tokens")

        let agyRow = model.rows[1]
        #expect(agyRow.title == "agy · 3P")
        #expect(agyRow.primaryText == "5h 64% · 週 31%")
        #expect(agyRow.todayTokensText == nil)

        #expect(model.lastUpdatedText(now: referenceNow.addingTimeInterval(180)) == "最後更新：3 分鐘前")
    }

    @Test func englishLocalizationTranslatesUsageSectionAndRows() throws {
        let english = try loadEnglishStrings()
        let aggregate = UsageAggregator.aggregate(
            snapshots: FakeUsageProvider.demoSnapshots(at: referenceNow),
            at: referenceNow
        )

        let model = L10n.withStrings(english) {
            UsageSectionModel(snapshot: aggregate, now: referenceNow, timeZone: utcTimeZone)
        }

        #expect(model.title == "Usage")
        let claudeRow = try #require(model.rows.first)
        #expect(claudeRow.primaryText == "5h 42% · wk 18%")
        #expect(claudeRow.resetText == "5h reset 1h26m · wk reset Dec 14")
        #expect(claudeRow.todayTokensText == "Today: 124.5K tokens")
    }

    @Test func unknownAndStaleRowsShowReasonAndStaleMarker() throws {
        let snapshots = [
            UsageSnapshot(
                provider: .claude,
                fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 42)!, resetsAt: referenceNow.addingTimeInterval(3_600)),
                updatedAt: referenceNow.addingTimeInterval(-900), // stale (> 600s)
                quotaStatus: .ok
            ),
            UsageSnapshot.unknown(provider: .codex, reason: "尚未登入", updatedAt: referenceNow),
        ]
        let aggregate = UsageAggregator.aggregate(snapshots: snapshots, at: referenceNow)
        let model = UsageSectionModel(snapshot: aggregate, now: referenceNow, timeZone: utcTimeZone)

        #expect(model.rows.count == 2)
        #expect(model.rows[0].isStale == true)
        #expect(model.rows[0].primaryText.contains("（過期）"))
        #expect(model.rows[1].statusKind == .unknown)
        #expect(model.rows[1].primaryText == "用量未知：尚未登入")
        #expect(model.rows[1].resetText == nil)
        #expect(model.rows[1].todayTokensText == nil)
    }

    @Test func partialTokenOnlyEntryShowsQuotaUnknownAlongsideTokens() throws {
        let snapshot = UsageSnapshot(
            provider: .claude,
            fiveHour: nil,
            weekly: nil,
            todayTokens: TokenUsage(inputTokens: 10_000, outputTokens: 2_000),
            updatedAt: referenceNow,
            quotaStatus: .ok,
            tokenStatus: .ok
        )
        let aggregate = UsageAggregator.aggregate(snapshots: [snapshot], at: referenceNow)
        let model = UsageSectionModel(snapshot: aggregate, now: referenceNow, timeZone: utcTimeZone)

        let row = try #require(model.rows.first)
        #expect(row.primaryText == "額度未知")
        #expect(row.todayTokensText == "今日：12K tokens")
    }

    @Test func quotaUnknownWithValidTokensShowsReasonAndTodayTokensInBothLanguages() throws {
        let claudeSummary = ClaudeDailyUsageSummary(
            todayTokens: TokenUsage(inputTokens: 10_000, outputTokens: 2_500),
            sessionTokens: ["sess-1": TokenUsage(inputTokens: 10_000, outputTokens: 2_500)],
            recordCount: 1
        )
        let snapshot = ClaudeUsageParser.makeSnapshot(from: claudeSummary, updatedAt: referenceNow)
        let aggregate = UsageAggregator.aggregate(snapshots: [snapshot], at: referenceNow)

        #expect(aggregate.hasAnyAvailableUsage == true)
        #expect(aggregate.mostUrgentFiveHour == nil)
        #expect(aggregate.sessionTodayTokens(for: "sess-1")?.totalTokens == 12_500)

        let zhModel = UsageSectionModel(snapshot: aggregate, now: referenceNow, timeZone: utcTimeZone)
        let zhRow = try #require(zhModel.rows.first)
        #expect(zhRow.statusKind == .unknown)
        #expect(zhRow.primaryText == "額度未知：本機無 5 小時／週額度快照")
        #expect(zhRow.resetText == nil)
        #expect(zhRow.todayTokensText == "今日：12.5K tokens")

        let english = try loadEnglishStrings()
        let enModel = L10n.withStrings(english) {
            let enSnapshot = ClaudeUsageParser.makeSnapshot(from: claudeSummary, updatedAt: referenceNow)
            let enAggregate = UsageAggregator.aggregate(snapshots: [enSnapshot], at: referenceNow)
            return UsageSectionModel(snapshot: enAggregate, now: referenceNow, timeZone: utcTimeZone)
        }
        let enRow = try #require(enModel.rows.first)
        #expect(enRow.statusKind == .unknown)
        #expect(enRow.primaryText == "Quota unknown: No local 5h/weekly quota snapshot")
        #expect(enRow.resetText == nil)
        #expect(enRow.todayTokensText == "Today: 12.5K tokens")
    }

    @Test func emptyAllDisabledAndMasterSwitchOffStates() {
        let empty = UsageAggregator.aggregate(snapshots: [], at: referenceNow)

        let noDataModel = UsageSectionModel(snapshot: empty, isEnabled: true, hasEnabledProviders: true, now: referenceNow)
        #expect(noDataModel.isVisible == true)
        #expect(noDataModel.rows.isEmpty)
        #expect(noDataModel.emptyStateText == "用量未知 — 尚未取得用量資料。")

        let allDisabledModel = UsageSectionModel(snapshot: empty, isEnabled: true, hasEnabledProviders: false, now: referenceNow)
        #expect(allDisabledModel.isVisible == true)
        #expect(allDisabledModel.rows.isEmpty)
        #expect(allDisabledModel.emptyStateText == "所有用量來源皆已在設定中關閉。")

        let masterOffModel = UsageSectionModel(snapshot: empty, isEnabled: false, hasEnabledProviders: false, now: referenceNow)
        #expect(masterOffModel.isVisible == false)
        #expect(masterOffModel.emptyStateText == nil)
    }
}

@MainActor
struct MenuBarUsageBadgeTests {
    @Test func menuBarUsageSummaryIsOffByDefault() {
        let settings = AppSettings(store: InMemorySettingsStore())
        let usage = UsageAggregateSnapshot.menuBarPreview(at: referenceNow)

        let presentation = MenuBarPresentation(
            snapshot: connectedStoreSnapshot(),
            settings: settings,
            emphasis: .none,
            usageSnapshot: usage,
            now: referenceNow,
            isBrandAssetAvailable: { _ in false }
        )

        #expect(settings.showMenuBarUsageSummary == false)
        #expect(presentation.usageBadge == nil)
    }

    @Test func menuBarUsageSummaryShowsHighestFiveHourPercentWithFullAccessibility() throws {
        let settings = AppSettings(store: InMemorySettingsStore())
        settings.showMenuBarUsageSummary = true

        let claude = UsageSnapshot(
            provider: .claude,
            fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 42)!, resetsAt: referenceNow.addingTimeInterval(5_160)),
            updatedAt: referenceNow,
            quotaStatus: .ok
        )
        let codex = UsageSnapshot(
            provider: .codex,
            fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 28)!, resetsAt: referenceNow.addingTimeInterval(7_200)),
            updatedAt: referenceNow,
            quotaStatus: .ok
        )
        let usage = UsageAggregator.aggregate(snapshots: [claude, codex], at: referenceNow)

        let presentation = MenuBarPresentation(
            snapshot: connectedStoreSnapshot(),
            settings: settings,
            emphasis: .none,
            usageSnapshot: usage,
            now: referenceNow,
            isBrandAssetAvailable: { _ in false }
        )

        let badge = try #require(presentation.usageBadge)
        #expect(badge.text == "◷ 42%")
        #expect(badge.provider == .claude)
        #expect(badge.accessibilityText == "Claude Code 5 小時用量 42%，1 小時 26 分鐘後重置")
        #expect(presentation.accessibilityText.contains(badge.accessibilityText))

        // 切換為英文時，無障礙文字同步切換
        let english = try loadEnglishStrings()
        let enPresentation = L10n.withStrings(english) {
            MenuBarPresentation(
                snapshot: connectedStoreSnapshot(),
                settings: settings,
                emphasis: .none,
                usageSnapshot: usage,
                now: referenceNow,
                isBrandAssetAvailable: { _ in false }
            )
        }
        #expect(enPresentation.usageBadge?.accessibilityText == "Claude Code 5-hour usage 42%, resets in 1 hour 26 minutes")
    }

    @Test func highestFiveHourSwitchesWhenAnotherProviderExceedsIt() throws {
        let settings = AppSettings(store: InMemorySettingsStore())
        settings.showMenuBarUsageSummary = true

        let claude = UsageSnapshot(
            provider: .claude,
            fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 42)!, resetsAt: referenceNow.addingTimeInterval(5_160)),
            updatedAt: referenceNow,
            quotaStatus: .ok
        )
        let codex = UsageSnapshot(
            provider: .codex,
            fiveHour: QuotaWindow(usedPercent: UsagePercent(used: 79)!, resetsAt: referenceNow.addingTimeInterval(1_800)),
            updatedAt: referenceNow,
            quotaStatus: .ok
        )
        let usage = UsageAggregator.aggregate(snapshots: [claude, codex], at: referenceNow)

        let presentation = MenuBarPresentation(
            snapshot: connectedStoreSnapshot(),
            settings: settings,
            emphasis: .none,
            usageSnapshot: usage,
            now: referenceNow,
            isBrandAssetAvailable: { _ in false }
        )

        let badge = try #require(presentation.usageBadge)
        #expect(badge.text == "◷ 79%")
        #expect(badge.provider == .codex)
    }

    @Test func allUnknownHidesMenuBarUsageBadge() {
        let settings = AppSettings(store: InMemorySettingsStore())
        settings.showMenuBarUsageSummary = true

        let usage = UsageAggregator.aggregate(
            snapshots: [
                .unknown(provider: .claude, reason: "No data", updatedAt: referenceNow),
                .unavailable(provider: .codex, reason: "CLI missing", updatedAt: referenceNow),
            ],
            at: referenceNow
        )

        let presentation = MenuBarPresentation(
            snapshot: connectedStoreSnapshot(),
            settings: settings,
            emphasis: .none,
            usageSnapshot: usage,
            now: referenceNow,
            isBrandAssetAvailable: { _ in false }
        )

        #expect(presentation.usageBadge == nil)
    }

    @Test func masterUsageToggleOffHidesMenuBarBadgeEvenWhenSummaryToggleIsOn() {
        let settings = AppSettings(store: InMemorySettingsStore())
        settings.showMenuBarUsageSummary = true
        settings.usageEnabled = false

        let usage = UsageAggregateSnapshot.menuBarPreview(at: referenceNow)
        let presentation = MenuBarPresentation(
            snapshot: connectedStoreSnapshot(),
            settings: settings,
            emphasis: .none,
            usageSnapshot: usage,
            now: referenceNow,
            isBrandAssetAvailable: { _ in false }
        )

        #expect(presentation.usageBadge == nil)
    }
}

@MainActor
struct UsageSettingsTests {
    @Test func usageSettingsDefaultsAndPersistenceAcrossRestart() {
        let store = InMemorySettingsStore()
        let before = AppSettings(store: store)

        #expect(before.usageEnabled == true)
        #expect(before.usageClaudeEnabled == true)
        #expect(before.usageAgyEnabled == true)
        #expect(before.usageCodexEnabled == true)
        #expect(before.showMenuBarUsageSummary == false)
        #expect(before.usagePollingIntervalMinutes == 5)
        #expect(before.enabledUsageProviders == Set(UsageProviderID.allCases))

        before.usageClaudeEnabled = false
        before.showMenuBarUsageSummary = true
        before.usagePollingIntervalMinutes = 10

        let after = AppSettings(store: store)
        #expect(after.usageEnabled == true)
        #expect(after.usageClaudeEnabled == false)
        #expect(after.usageAgyEnabled == true)
        #expect(after.usageCodexEnabled == true)
        #expect(after.showMenuBarUsageSummary == true)
        #expect(after.usagePollingIntervalMinutes == 10)
        #expect(after.enabledUsageProviders == [.agy, .codex])
    }

    @Test func pollingIntervalIsClampedBetweenOneAndFifteenMinutes() {
        let store = InMemorySettingsStore()
        let settings = AppSettings(store: store)

        settings.usagePollingIntervalMinutes = 0
        #expect(settings.usagePollingIntervalMinutes == 1)
        #expect(store.integer(forKey: AppSettings.Key.usagePollingIntervalMinutes) == 1)

        settings.usagePollingIntervalMinutes = 30
        #expect(settings.usagePollingIntervalMinutes == 15)
        #expect(store.integer(forKey: AppSettings.Key.usagePollingIntervalMinutes) == 15)

        store.set(-5, forKey: AppSettings.Key.usagePollingIntervalMinutes)
        let reloaded = AppSettings(store: store)
        #expect(reloaded.usagePollingIntervalMinutes == 1)
    }

    @Test func masterToggleOffEmptiesEnabledUsageProvidersWithoutErasingIndividualChoices() {
        let settings = AppSettings(store: InMemorySettingsStore())
        settings.usageAgyEnabled = false
        settings.usageEnabled = false

        #expect(settings.enabledUsageProviders.isEmpty)

        settings.usageEnabled = true
        #expect(settings.enabledUsageProviders == [.claude, .codex])
    }
}
