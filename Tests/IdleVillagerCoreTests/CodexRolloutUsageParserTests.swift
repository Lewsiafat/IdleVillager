import Foundation
import Testing
import IdleVillagerCore

private func makeCalendar(secondsFromGMT: Int = 0) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: secondsFromGMT)!
    return calendar
}

private func utcDate(_ iso: String) -> Date {
    try! Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(iso)
}

private func jsonlData(_ lines: [String]) -> Data {
    Data((lines.joined(separator: "\n") + "\n").utf8)
}

struct CodexRolloutUsageParserTests {
    private let utcCalendar = makeCalendar(secondsFromGMT: 0)
    private let todayNow = utcDate("2026-12-10T15:00:00Z")

    @Test func parsesCompleteTokenCountEventsUsingLatestCumulativeTotalWithoutDoubleCountingCache() {
        let data = jsonlData([
            #"{"timestamp":"2026-12-10T08:00:00.000Z","type":"session_meta","payload":{"id":"sess-alpha","cwd":"/tmp/synthetic"}}"#,
            #"{"timestamp":"2026-12-10T08:01:00.123Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200},"last_token_usage":{"input_tokens":1000,"cached_input_tokens":600,"output_tokens":200,"reasoning_output_tokens":50,"total_tokens":1200},"model_context_window":200000}}}"#,
            // Second turn updates cumulative totals
            #"{"timestamp":"2026-12-10T08:05:00.456789123Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":26549,"cached_input_tokens":22272,"output_tokens":1590,"reasoning_output_tokens":1152,"total_tokens":28139},"last_token_usage":{"input_tokens":6245,"cached_input_tokens":5376,"output_tokens":407,"reasoning_output_tokens":320,"total_tokens":6652},"model_context_window":272000}}}"#,
            // Duplicate event with identical cumulative totals must not double-count
            #"{"timestamp":"2026-12-10T08:05:01Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":26549,"cached_input_tokens":22272,"output_tokens":1590,"reasoning_output_tokens":1152,"total_tokens":28139},"last_token_usage":{"input_tokens":6245,"cached_input_tokens":5376,"output_tokens":407,"reasoning_output_tokens":320,"total_tokens":6652}}}}"#,
        ])

        let parsed = CodexRolloutUsageParser.parseRolloutFile(
            data: data,
            fallbackSessionID: "fallback-id",
            now: todayNow,
            calendar: utcCalendar
        )

        #expect(parsed.sessionID == "sess-alpha")
        #expect(parsed.hasTokenCountEvents == true)
        #expect(parsed.todayTokens == TokenUsage(
            inputTokens: 26_549 - 22_272,
            outputTokens: 1_590,
            cacheCreationTokens: 0,
            cacheReadTokens: 22_272
        ))
        // Matches Codex total_tokens (26549 + 1590 = 28139) with zero double-counting
        #expect(parsed.todayTokens?.totalTokens == 28_139)
    }

    @Test func mapsCacheWriteInputTokensWithoutDoubleCountingInput() {
        let data = jsonlData([
            #"{"timestamp":"2026-12-10T09:00:00Z","type":"session_meta","payload":{"id":"sess-cache-write"}}"#,
            #"{"timestamp":"2026-12-10T09:01:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":6000,"cache_write_input_tokens":1500,"output_tokens":500,"total_tokens":10500}}}}"#,
        ])

        let parsed = CodexRolloutUsageParser.parseRolloutFile(
            data: data,
            fallbackSessionID: "fallback",
            now: todayNow,
            calendar: utcCalendar
        )

        #expect(parsed.todayTokens == TokenUsage(
            inputTokens: 2_500,
            outputTokens: 500,
            cacheCreationTokens: 1_500,
            cacheReadTokens: 6_000
        ))
        #expect(parsed.todayTokens?.totalTokens == 10_500)
    }

    @Test func handlesMissingTokenCountAndNullInfoAndMalformedLines() {
        let legacyData = jsonlData([
            #"{"timestamp":"2026-12-10T08:00:00Z","type":"session_meta","payload":{"id":"sess-legacy"}}"#,
            #"{"timestamp":"2026-12-10T08:00:01Z","type":"response_item","payload":{"type":"message","role":"user","content":[{"type":"input_text","text":"SYNTHETIC_PROMPT_MUST_NOT_LEAK"}]}}"#,
            #"{"timestamp":"2026-12-10T08:00:02Z","type":"event_msg","payload":{"type":"token_count","info":null}}"#,
            "not valid json at all",
            "",
        ])

        let parsed = CodexRolloutUsageParser.parseRolloutFile(
            data: legacyData,
            fallbackSessionID: "fallback-legacy",
            now: todayNow,
            calendar: utcCalendar
        )

        #expect(parsed.sessionID == "sess-legacy")
        #expect(parsed.hasTokenCountEvents == false)
        #expect(parsed.todayTokens == nil)

        let snapshot = CodexRolloutUsageParser.buildSnapshot(
            from: [parsed],
            hasRolloutFiles: true,
            updatedAt: todayNow
        )
        #expect(snapshot.provider == .codex)
        #expect(snapshot.fiveHour == nil)
        #expect(snapshot.weekly == nil)
        #expect(snapshot.todayTokens == nil)
        #expect(snapshot.sessionTokens.isEmpty)
        #expect(snapshot.quotaStatus == .unknown(reason: CodexRolloutUsageParser.noTokenCountEventsReason))
        #expect(snapshot.tokenStatus == .unknown(reason: CodexRolloutUsageParser.noTokenCountEventsReason))
    }

    @Test func fallsBackToSummingLastTokenUsageWhenTotalTokenUsageIsAbsent() {
        let data = jsonlData([
            #"{"timestamp":"2026-12-10T10:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50}}}}"#,
            #"{"timestamp":"2026-12-10T10:02:00Z","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":700,"cached_input_tokens":300,"output_tokens":80}}}}"#,
        ])

        let parsed = CodexRolloutUsageParser.parseRolloutFile(
            data: data,
            fallbackSessionID: "sess-last-only",
            now: todayNow,
            calendar: utcCalendar
        )

        #expect(parsed.sessionID == "sess-last-only")
        #expect(parsed.hasTokenCountEvents == true)
        #expect(parsed.todayTokens == TokenUsage(
            inputTokens: 800,
            outputTokens: 130,
            cacheCreationTokens: 0,
            cacheReadTokens: 400
        ))
        #expect(parsed.todayTokens?.totalTokens == 1_330)
    }

    @Test func computesTodayDeltaForCrossDaySessionAndExcludesYesterdayOnlySession() {
        let crossDayData = jsonlData([
            #"{"timestamp":"2026-12-09T23:40:00Z","type":"session_meta","payload":{"id":"sess-cross-day"}}"#,
            #"{"timestamp":"2026-12-09T23:50:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":10000,"cached_input_tokens":8000,"output_tokens":1000,"total_tokens":11000}}}}"#,
            #"{"timestamp":"2026-12-10T00:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":15000,"cached_input_tokens":12000,"output_tokens":1500,"total_tokens":16500}}}}"#,
        ])

        let yesterdayOnlyData = jsonlData([
            #"{"timestamp":"2026-12-09T20:00:00Z","type":"session_meta","payload":{"id":"sess-yesterday"}}"#,
            #"{"timestamp":"2026-12-09T20:05:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":4000,"cached_input_tokens":2000,"output_tokens":300,"total_tokens":4300}}}}"#,
        ])

        let crossDay = CodexRolloutUsageParser.parseRolloutFile(
            data: crossDayData,
            fallbackSessionID: "fallback-1",
            now: todayNow,
            calendar: utcCalendar
        )
        let yesterdayOnly = CodexRolloutUsageParser.parseRolloutFile(
            data: yesterdayOnlyData,
            fallbackSessionID: "fallback-2",
            now: todayNow,
            calendar: utcCalendar
        )

        #expect(crossDay.todayTokens == TokenUsage(
            inputTokens: 1_000,
            outputTokens: 500,
            cacheCreationTokens: 0,
            cacheReadTokens: 4_000
        ))
        #expect(crossDay.todayTokens?.totalTokens == 5_500)

        #expect(yesterdayOnly.hasTokenCountEvents == true)
        #expect(yesterdayOnly.todayTokens == nil)

        // When only yesterday's session exists, todayTokens is zero (valid token_count logs exist)
        let zeroTodaySnapshot = CodexRolloutUsageParser.buildSnapshot(
            from: [yesterdayOnly],
            hasRolloutFiles: true,
            updatedAt: todayNow
        )
        #expect(zeroTodaySnapshot.todayTokens == .zero)
        #expect(zeroTodaySnapshot.sessionTokens.isEmpty)
        #expect(zeroTodaySnapshot.fiveHour == nil)
        #expect(zeroTodaySnapshot.weekly == nil)
        #expect(zeroTodaySnapshot.quotaStatus == .unknown(reason: CodexRolloutUsageParser.quotaNotIntegratedReason))
        #expect(zeroTodaySnapshot.tokenStatus == .ok)
    }

    @Test func respectsInjectedCalendarTimezoneForDayBoundary() {
        // 2026-12-09T16:30:00Z is 2026-12-10 00:30:00 in UTC+8 (Taipei),
        // but still 2026-12-09 in UTC.
        let data = jsonlData([
            #"{"timestamp":"2026-12-09T16:30:00Z","type":"session_meta","payload":{"id":"sess-tz"}}"#,
            #"{"timestamp":"2026-12-09T16:30:05Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":2000,"cached_input_tokens":500,"output_tokens":250}}}}"#,
        ])

        let taipeiCalendar = makeCalendar(secondsFromGMT: 8 * 3600)
        let nowInTaipeiMorning = utcDate("2026-12-10T02:00:00Z") // 10:00+08:00 on Dec 10

        let parsedTaipei = CodexRolloutUsageParser.parseRolloutFile(
            data: data,
            fallbackSessionID: "fallback",
            now: nowInTaipeiMorning,
            calendar: taipeiCalendar
        )
        #expect(parsedTaipei.todayTokens?.totalTokens == 2_250)

        let parsedUTC = CodexRolloutUsageParser.parseRolloutFile(
            data: data,
            fallbackSessionID: "fallback",
            now: nowInTaipeiMorning,
            calendar: utcCalendar
        )
        #expect(parsedUTC.todayTokens == nil)
    }

    @Test func aggregatesMultipleSessionsAndKeepsFiveHourAndWeeklyNilWithUnknownReason() throws {
        let s1 = CodexRolloutUsageParser.parseRolloutFile(
            data: jsonlData([
                #"{"timestamp":"2026-12-10T09:00:00Z","type":"session_meta","payload":{"id":"sess-1"}}"#,
                #"{"timestamp":"2026-12-10T09:10:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":3000,"cached_input_tokens":1000,"output_tokens":400}}}}"#,
            ]),
            fallbackSessionID: "fallback-1",
            now: todayNow,
            calendar: utcCalendar
        )
        let s2 = CodexRolloutUsageParser.parseRolloutFile(
            data: jsonlData([
                // No session_meta -> uses fallbackSessionID
                #"{"timestamp":"2026-12-10T11:00:00Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":5000,"cached_input_tokens":4000,"output_tokens":600}}}}"#,
            ]),
            fallbackSessionID: CodexRolloutUsageParser.fallbackSessionID(
                fromFilename: "rollout-2026-12-10T11-00-00-019a1234-5678-7abc-def0-123456789abc.jsonl"
            ),
            now: todayNow,
            calendar: utcCalendar
        )

        let snapshot = CodexRolloutUsageParser.buildSnapshot(
            from: [s1, s2],
            hasRolloutFiles: true,
            updatedAt: todayNow
        )

        #expect(snapshot.provider == .codex)
        #expect(snapshot.modelGroup == nil)
        #expect(snapshot.fiveHour == nil)
        #expect(snapshot.weekly == nil)
        #expect(snapshot.quotaStatus == .unknown(reason: CodexRolloutUsageParser.quotaNotIntegratedReason))
        #expect(snapshot.tokenStatus == .ok)
        #expect(snapshot.todayTokens == TokenUsage(
            inputTokens: 3_000,
            outputTokens: 1_000,
            cacheCreationTokens: 0,
            cacheReadTokens: 5_000
        ))
        #expect(snapshot.todayTokens?.totalTokens == 9_000)
        #expect(snapshot.sessionTokens["sess-1"]?.totalTokens == 3_400)
        #expect(snapshot.sessionTokens["019a1234-5678-7abc-def0-123456789abc"]?.totalTokens == 5_600)
    }

    @Test func returnsUnknownWithoutTokensWhenNoRolloutFilesExist() {
        let snapshot = CodexRolloutUsageParser.buildSnapshot(
            from: [],
            hasRolloutFiles: false,
            updatedAt: todayNow
        )

        #expect(snapshot.provider == .codex)
        #expect(snapshot.fiveHour == nil)
        #expect(snapshot.weekly == nil)
        #expect(snapshot.todayTokens == nil)
        #expect(snapshot.sessionTokens.isEmpty)
        #expect(snapshot.quotaStatus == .unknown(reason: CodexRolloutUsageParser.noSessionLogsReason))
        #expect(snapshot.tokenStatus == .unknown(reason: CodexRolloutUsageParser.noSessionLogsReason))
    }

    @Test func ignoresNonTokenCountEventsAndNeverRetainsConversationContent() throws {
        let sentinel = "SYNTHETIC_SECRET_PROMPT_DO_NOT_RETAIN"
        let data = jsonlData([
            #"{"timestamp":"2026-12-10T08:00:00Z","type":"session_meta","payload":{"id":"sess-privacy","instructions":"\#(sentinel)"}}"#,
            #"{"timestamp":"2026-12-10T08:00:01Z","type":"response_item","payload":{"type":"message","role":"user","content":"\#(sentinel)"}}"#,
            #"{"timestamp":"2026-12-10T08:00:02Z","type":"turn_context","payload":{"prompt":"\#(sentinel)"}}"#,
            #"{"timestamp":"2026-12-10T08:00:03Z","type":"event_msg","payload":{"type":"agent_message","message":"\#(sentinel)"}}"#,
            #"{"timestamp":"2026-12-10T08:00:04Z","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":500,"cached_input_tokens":100,"output_tokens":50}}}}"#,
        ])

        let parsed = CodexRolloutUsageParser.parseRolloutFile(
            data: data,
            fallbackSessionID: "fallback",
            now: todayNow,
            calendar: utcCalendar
        )
        let snapshot = CodexRolloutUsageParser.buildSnapshot(
            from: [parsed],
            hasRolloutFiles: true,
            updatedAt: todayNow
        )

        let encoded = String(decoding: try JSONEncoder().encode(snapshot), as: UTF8.self)
        #expect(!encoded.contains(sentinel))
        #expect(snapshot.todayTokens?.totalTokens == 550)
    }

    @Test func fallbackSessionIDExtractsUUIDOrUsesStem() {
        #expect(
            CodexRolloutUsageParser.fallbackSessionID(
                fromFilename: "rollout-2026-12-10T09-00-00-019a1234-5678-7abc-def0-123456789abc.jsonl"
            ) == "019a1234-5678-7abc-def0-123456789abc"
        )
        #expect(
            CodexRolloutUsageParser.fallbackSessionID(
                fromFilename: "rollout-legacy-session.jsonl"
            ) == "rollout-legacy-session"
        )
    }
}
