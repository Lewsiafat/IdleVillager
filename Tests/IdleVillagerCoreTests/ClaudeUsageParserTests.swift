import Foundation
import Testing
import IdleVillagerCore

private func makeCalendar(secondsFromGMT: Int) -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: secondsFromGMT)!
    return calendar
}

private func makeISO8601Date(_ value: String) throws -> Date {
    if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
        return date
    }
    return try Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(value)
}

struct ClaudeUsageParserTests {
    @Test func parsesFullUsageFieldsAndIgnoresNonUsageFields() throws {
        let jsonl = """
        {"type":"assistant","timestamp":"2026-12-10T02:15:30.456Z","sessionId":"sess-alpha","requestId":"req-1","message":{"id":"msg-1","model":"claude-sonnet-4-5","content":[{"type":"text","text":"synthetic-placeholder"}],"usage":{"input_tokens":120,"output_tokens":45,"cache_creation_input_tokens":300,"cache_read_input_tokens":1500}}}
        """

        let result = ClaudeUsageParser.parse(jsonl: jsonl)
        #expect(result.malformedLineCount == 0)
        #expect(result.records.count == 1)

        let record = try #require(result.records.first)
        #expect(record.sessionID == "sess-alpha")
        #expect(record.model == "claude-sonnet-4-5")
        #expect(record.deduplicationKey == "msg-1:req-1")
        #expect(record.tokens == TokenUsage(
            inputTokens: 120,
            outputTokens: 45,
            cacheCreationTokens: 300,
            cacheReadTokens: 1500
        ))
        #expect(record.tokens.totalTokens == 1965)
    }

    @Test func handlesMissingCacheFieldsAndSnakeCaseSessionID() throws {
        let jsonl = """
        {"timestamp":"2026-12-10T03:00:00Z","session_id":"sess-snake","message":{"model":"claude-opus-4-1","usage":{"input_tokens":80,"output_tokens":20}}}
        {"timestamp":"2026-12-10T03:05:00+08:00","message":{"usage":{"cache_read_input_tokens":500}}}
        {"timestamp":"2026-12-10T03:10:00Z","message":{"usage":{}}}
        """

        let result = ClaudeUsageParser.parse(jsonl: jsonl, fallbackSessionID: "sess-fallback")
        #expect(result.malformedLineCount == 0)
        #expect(result.records.count == 3)

        #expect(result.records[0].sessionID == "sess-snake")
        #expect(result.records[0].tokens == TokenUsage(inputTokens: 80, outputTokens: 20))

        #expect(result.records[1].sessionID == "sess-fallback")
        #expect(result.records[1].tokens == TokenUsage(cacheReadTokens: 500))

        #expect(result.records[2].sessionID == "sess-fallback")
        #expect(result.records[2].tokens == .zero)
    }

    @Test func handlesEmptyAndWhitespaceOnlyFiles() {
        let empty = ClaudeUsageParser.parse(jsonl: "")
        #expect(empty.records.isEmpty)
        #expect(empty.malformedLineCount == 0)

        let whitespace = ClaudeUsageParser.parse(jsonl: "   \n\t\r\n  ")
        #expect(whitespace.records.isEmpty)
        #expect(whitespace.malformedLineCount == 0)
    }

    @Test func skipsCorruptedAndNonUsageLinesWithoutFailingValidRecords() throws {
        let jsonl = """
        {"type":"user","timestamp":"2026-12-10T02:00:00Z","sessionId":"sess-1","message":{"role":"user","content":"synthetic-user-line"}}
        {"type":"progress","timestamp":"2026-12-10T02:00:01Z","note":"contains word \\"usage\\" but has no message.usage"}
        not-a-json-line
        {"timestamp":"2026-12-10T02:00:02Z","message":{"usage":{"input_tokens":100
        {"timestamp":"2026-12-10T02:01:00Z","sessionId":"sess-1","message":{"usage":{"input_tokens":42,"output_tokens":8}}}
        {"sessionId":"sess-1","message":{"usage":{"input_tokens":999,"output_tokens":1}}}
        {"timestamp":"not-a-date","sessionId":"sess-1","message":{"usage":{"input_tokens":999,"output_tokens":1}}}
        """

        let result = ClaudeUsageParser.parse(jsonl: jsonl)
        #expect(result.malformedLineCount == 2)
        #expect(result.records.count == 1)

        let record = try #require(result.records.first)
        #expect(record.sessionID == "sess-1")
        #expect(record.tokens == TokenUsage(inputTokens: 42, outputTokens: 8))
    }

    @Test func deduplicatesRepeatedMessageAndRequestPairs() throws {
        let jsonl = """
        {"timestamp":"2026-12-10T02:02:06.047Z","sessionId":"sess-1","requestId":"req-dup","message":{"id":"msg-dup","usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}}}
        {"timestamp":"2026-12-10T02:02:06.090Z","sessionId":"sess-1","requestId":"req-dup","message":{"id":"msg-dup","usage":{"input_tokens":10,"output_tokens":50,"cache_creation_input_tokens":100,"cache_read_input_tokens":200}}}
        {"timestamp":"2026-12-10T02:03:00.000Z","sessionId":"sess-1","requestId":"req-new","message":{"id":"msg-new","usage":{"input_tokens":5,"output_tokens":25}}}
        {"timestamp":"2026-12-10T02:04:00.000Z","sessionId":"sess-1","message":{"usage":{"input_tokens":7,"output_tokens":3}}}
        {"timestamp":"2026-12-10T02:04:01.000Z","sessionId":"sess-1","message":{"usage":{"input_tokens":7,"output_tokens":3}}}
        """

        let parsed = ClaudeUsageParser.parse(jsonl: jsonl)
        #expect(parsed.records.count == 5)

        let calendar = makeCalendar(secondsFromGMT: 0)
        let now = try makeISO8601Date("2026-12-10T12:00:00Z")
        let summary = ClaudeUsageParser.aggregateToday(records: parsed.records, now: now, calendar: calendar)

        // msg-dup:req-dup 只計一次，加上 msg-new:req-new 與兩筆無去重鍵的紀錄，共 4 筆
        #expect(summary.recordCount == 4)
        #expect(summary.todayTokens == TokenUsage(
            inputTokens: 29,
            outputTokens: 81,
            cacheCreationTokens: 100,
            cacheReadTokens: 200
        ))
        #expect(summary.sessionTokens["sess-1"] == summary.todayTokens)
    }

    @Test func aggregatesOnlyTodayInLocalTimezoneAndSplitsPerSession() throws {
        // UTC+8：2026-12-10 的邊界是 2026-12-09T16:00:00Z ..< 2026-12-10T16:00:00Z
        let taipeiCalendar = makeCalendar(secondsFromGMT: 8 * 3600)
        let now = try makeISO8601Date("2026-12-10T10:30:00+08:00")

        let jsonl = """
        {"timestamp":"2026-12-09T15:59:59Z","sessionId":"sess-a","message":{"usage":{"input_tokens":1000,"output_tokens":500}}}
        {"timestamp":"2026-12-09T16:00:00Z","sessionId":"sess-a","message":{"usage":{"input_tokens":100,"output_tokens":50,"cache_creation_input_tokens":10,"cache_read_input_tokens":20}}}
        {"timestamp":"2026-12-10T02:00:00Z","sessionId":"sess-b","message":{"usage":{"input_tokens":200,"output_tokens":80,"cache_read_input_tokens":40}}}
        {"timestamp":"2026-12-10T15:59:59Z","sessionId":"sess-a","message":{"usage":{"input_tokens":50,"output_tokens":25}}}
        {"timestamp":"2026-12-10T16:00:00Z","sessionId":"sess-b","message":{"usage":{"input_tokens":9999,"output_tokens":9999}}}
        """

        let parsed = ClaudeUsageParser.parse(jsonl: jsonl)
        let summary = ClaudeUsageParser.aggregateToday(records: parsed.records, now: now, calendar: taipeiCalendar)

        #expect(summary.recordCount == 3)
        #expect(summary.todayTokens == TokenUsage(
            inputTokens: 350,
            outputTokens: 155,
            cacheCreationTokens: 10,
            cacheReadTokens: 60
        ))
        #expect(summary.sessionTokens["sess-a"] == TokenUsage(
            inputTokens: 150,
            outputTokens: 75,
            cacheCreationTokens: 10,
            cacheReadTokens: 20
        ))
        #expect(summary.sessionTokens["sess-b"] == TokenUsage(
            inputTokens: 200,
            outputTokens: 80,
            cacheCreationTokens: 0,
            cacheReadTokens: 40
        ))
    }

    @Test func makeSnapshotLeavesQuotaNilWithUnknownReasonAndNeverShowsZeroPercent() throws {
        let now = try makeISO8601Date("2026-12-10T10:30:00+08:00")
        let summary = ClaudeDailyUsageSummary(
            todayTokens: TokenUsage(inputTokens: 500, outputTokens: 120, cacheCreationTokens: 30, cacheReadTokens: 800),
            sessionTokens: ["sess-1": TokenUsage(inputTokens: 500, outputTokens: 120, cacheCreationTokens: 30, cacheReadTokens: 800)],
            recordCount: 2
        )

        let snapshot = ClaudeUsageParser.makeSnapshot(from: summary, updatedAt: now)
        #expect(snapshot.provider == .claude)
        #expect(snapshot.modelGroup == nil)
        #expect(snapshot.fiveHour == nil)
        #expect(snapshot.weekly == nil)
        #expect(snapshot.todayTokens == summary.todayTokens)
        #expect(snapshot.sessionTokens == summary.sessionTokens)
        #expect(snapshot.updatedAt == now)
        #expect(snapshot.quotaStatus == .unknown(reason: ClaudeUsageParser.missingQuotaReason))
        #expect(snapshot.quotaStatus.isOK == false)
        #expect(snapshot.quotaStatus.statusReason == ClaudeUsageParser.missingQuotaReason)
        #expect(snapshot.quotaStatus.reason == ClaudeUsageParser.missingQuotaReason.localizedText)
        #expect(snapshot.tokenStatus == .ok)
        #expect(snapshot.hasAnyOKStatus == true)

        let aggregated = UsageAggregator.aggregate(snapshots: [snapshot], at: now)
        #expect(aggregated.hasAnyAvailableUsage == true)
        #expect(aggregated.sessionTodayTokens(for: "sess-1") == summary.todayTokens)
        #expect(aggregated.mostUrgentFiveHour == nil)
    }

    @Test func splitAtLastNewlineSeparatesCompleteChunkAndPartialTail() {
        let withTail = Data("{\"a\":1}\n{\"b\":2}\n{\"c\":".utf8)
        let split1 = ClaudeUsageParser.splitAtLastNewline(withTail)
        #expect(String(data: split1.complete, encoding: .utf8) == "{\"a\":1}\n{\"b\":2}\n")
        #expect(String(data: split1.trailing, encoding: .utf8) == "{\"c\":")
        #expect(split1.completeByteCount == split1.complete.count)

        let completeOnly = Data("{\"a\":1}\n".utf8)
        let split2 = ClaudeUsageParser.splitAtLastNewline(completeOnly)
        #expect(split2.complete == completeOnly)
        #expect(split2.trailing.isEmpty)
        #expect(split2.completeByteCount == completeOnly.count)

        let noNewline = Data("{\"a\":1}".utf8)
        let split3 = ClaudeUsageParser.splitAtLastNewline(noNewline)
        #expect(split3.complete.isEmpty)
        #expect(split3.trailing == noNewline)
        #expect(split3.completeByteCount == 0)
    }
}
