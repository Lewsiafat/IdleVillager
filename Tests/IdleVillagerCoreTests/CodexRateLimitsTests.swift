import Foundation
import Testing
import IdleVillagerCore

/// Codex `token_count.rate_limits` → 5h／週／30 天額度窗口。全部使用合成資料。
struct CodexRateLimitsTests {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private let now = Date(timeIntervalSince1970: 1_796_911_200) // 2026-12-10T14:00:00Z
    private let future = 1_797_000_000 // 之後才重置

    private let usage = #""info":{"total_token_usage":{"input_tokens":100,"cached_input_tokens":0,"output_tokens":10,"total_tokens":110}}"#

    private func line(_ time: String, rateLimits: String) -> String {
        #"{"timestamp":"\#(time)","type":"event_msg","payload":{"type":"token_count",\#(usage),"rate_limits":\#(rateLimits)}}"#
    }

    private func snapshot(_ lines: [String]) -> UsageSnapshot {
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        let parsed = CodexRolloutUsageParser.parseRolloutFile(
            data: data, fallbackSessionID: "s", now: now, calendar: utcCalendar
        )
        return CodexRolloutUsageParser.buildSnapshot(from: [parsed], hasRolloutFiles: true, updatedAt: now)
    }

    @Test func mapsFiveHourAndWeeklyByWindowMinutes() {
        let s = snapshot([
            line("2026-12-10T13:00:00Z", rateLimits: #"{"primary":{"used_percent":42.0,"window_minutes":300,"resets_at":\#(future)},"secondary":{"used_percent":18.0,"window_minutes":10080,"resets_at":\#(future)},"plan_type":"plus"}"#),
        ])
        #expect(s.quotaStatus == .ok)
        #expect(s.fiveHour?.usedPercent.rounded == 42)
        #expect(s.weekly?.usedPercent.rounded == 18)
        #expect(s.monthly == nil)
        #expect(s.todayTokens?.totalTokens == 110)
    }

    @Test func mapsThirtyDayWindowForFreePlan() {
        let s = snapshot([
            line("2026-12-10T13:00:00Z", rateLimits: #"{"primary":{"used_percent":7.5,"window_minutes":43200,"resets_at":\#(future)},"secondary":null,"plan_type":"free"}"#),
        ])
        #expect(s.quotaStatus == .ok)
        #expect(s.fiveHour == nil)
        #expect(s.weekly == nil)
        #expect(s.monthly?.usedPercent.rounded == 8)
    }

    @Test func usesLatestRateLimitsAndDropsWindowsPastReset() {
        let s = snapshot([
            line("2026-12-10T12:00:00Z", rateLimits: #"{"primary":{"used_percent":90.0,"window_minutes":300,"resets_at":\#(future)}}"#),
            line("2026-12-10T13:00:00Z", rateLimits: #"{"primary":{"used_percent":5.0,"window_minutes":300,"resets_at":1796900000},"secondary":{"used_percent":30.0,"window_minutes":10080,"resets_at":\#(future)}}"#),
        ])
        // 最新一筆的 5h 已過重置時間，不顯示舊數字；週照常。
        #expect(s.fiveHour == nil)
        #expect(s.weekly?.usedPercent.rounded == 30)
        #expect(s.quotaStatus == .ok)
    }

    @Test func unknownWhenNoRateLimitsOrUnknownWindow() {
        let none = snapshot([
            #"{"timestamp":"2026-12-10T13:00:00Z","type":"event_msg","payload":{"type":"token_count",\#(usage)}}"#,
        ])
        #expect(none.quotaStatus == .unknown(reason: CodexRolloutUsageParser.quotaNotIntegratedReason))
        #expect(none.tokenStatus == .ok)

        let odd = snapshot([
            line("2026-12-10T13:00:00Z", rateLimits: #"{"primary":{"used_percent":50.0,"window_minutes":60,"resets_at":\#(future)}}"#),
        ])
        #expect(odd.quotaStatus == .unknown(reason: CodexRolloutUsageParser.quotaNotIntegratedReason))
    }

    @Test func malformedRateLimitsDoNotBreakTokenCount() {
        let s = snapshot([
            line("2026-12-10T13:00:00Z", rateLimits: #"{"primary":"broken"}"#),
        ])
        #expect(s.todayTokens?.totalTokens == 110)
        #expect(s.tokenStatus == .ok)
    }
}
