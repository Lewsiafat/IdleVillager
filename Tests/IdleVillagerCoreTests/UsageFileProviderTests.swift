import Foundation
import Testing
@testable import IdleVillagerCore

private final class MutableClock: @unchecked Sendable {
    private let lock = NSLock()
    private var current: Date

    init(_ initial: Date) {
        self.current = initial
    }

    func now() -> Date {
        lock.lock()
        defer { lock.unlock() }
        return current
    }

    func set(_ date: Date) {
        lock.lock()
        current = date
        lock.unlock()
    }
}

private func utcCalendar() -> Calendar {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(secondsFromGMT: 0)!
    return calendar
}

private func makeUTCDate(
    year: Int,
    month: Int,
    day: Int,
    hour: Int,
    minute: Int = 0,
    second: Int = 0
) -> Date {
    var components = DateComponents()
    components.calendar = utcCalendar()
    components.timeZone = TimeZone(secondsFromGMT: 0)
    components.year = year
    components.month = month
    components.day = day
    components.hour = hour
    components.minute = minute
    components.second = second
    return components.date!
}

// MARK: - ClaudeUsageProvider Tests

@Suite("ClaudeUsageProvider 增量快取與邊界行為")
struct ClaudeUsageProviderTests {
    private let rootDir = URL(fileURLWithPath: "/virtual/claude/projects", isDirectory: true)

    private func claudeLine(
        timestamp: String,
        sessionID: String,
        messageID: String,
        requestID: String,
        input: Int,
        output: Int
    ) -> String {
        """
        {"timestamp":"\(timestamp)","sessionId":"\(sessionID)","requestId":"\(requestID)","message":{"id":"\(messageID)","model":"claude-sonnet-4","usage":{"input_tokens":\(input),"output_tokens":\(output)}}}
        """
    }

    @Test func fileGrowthReadsOnlyAppendedBytesAndSkipsUnchangedFile() async throws {
        let day1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10)
        let clock = MutableClock(day1)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileURL = rootDir.appendingPathComponent("proj-a/session-1.jsonl")

        let line1 = claudeLine(
            timestamp: "2026-12-10T09:00:00Z",
            sessionID: "sess-1",
            messageID: "m1",
            requestID: "r1",
            input: 100,
            output: 20
        ) + "\n"
        source.writeFile(at: fileURL, content: line1, modificationDate: day1)

        let provider = ClaudeUsageProvider(
            projectsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { clock.now() }
        )

        let first = try await provider.fetchUsage()
        #expect(first.count == 1)
        #expect(first[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 20))
        #expect(first[0].sessionTokens["sess-1"] == TokenUsage(inputTokens: 100, outputTokens: 20))
        #expect(source.readCalls == [.init(url: fileURL, offset: 0)])

        // 檔案未變動：不應再次讀取
        source.clearReadCalls()
        let unchanged = try await provider.fetchUsage()
        #expect(unchanged[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 20))
        #expect(source.readCalls.isEmpty)

        // 檔案長大：只應從上次換行位元組位移開始讀取
        let expectedOffset = UInt64(Data(line1.utf8).count)
        let line2 = claudeLine(
            timestamp: "2026-12-10T10:05:00Z",
            sessionID: "sess-1",
            messageID: "m2",
            requestID: "r2",
            input: 50,
            output: 10
        ) + "\n"
        let t2 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10, minute: 6)
        clock.set(t2)
        source.appendToFile(at: fileURL, content: line2, modificationDate: t2)

        let grown = try await provider.fetchUsage()
        #expect(source.readCalls == [.init(url: fileURL, offset: expectedOffset)])
        #expect(grown[0].todayTokens == TokenUsage(inputTokens: 150, outputTokens: 30))
        #expect(grown[0].sessionTokens["sess-1"] == TokenUsage(inputTokens: 150, outputTokens: 30))
    }

    @Test func incompleteTrailingLineIsReparsedWhenCompletedWithoutDoubleCounting() async throws {
        let t1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10)
        let clock = MutableClock(t1)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileURL = rootDir.appendingPathComponent("proj-a/session-1.jsonl")

        let line1 = claudeLine(
            timestamp: "2026-12-10T09:00:00Z",
            sessionID: "sess-1",
            messageID: "m1",
            requestID: "r1",
            input: 100,
            output: 20
        ) + "\n"
        let line2Full = claudeLine(
            timestamp: "2026-12-10T10:00:00Z",
            sessionID: "sess-1",
            messageID: "m2",
            requestID: "r2",
            input: 40,
            output: 10
        )
        let splitPoint = line2Full.index(line2Full.startIndex, offsetBy: 30)
        let line2Head = String(line2Full[..<splitPoint])
        let line2Tail = String(line2Full[splitPoint...])

        source.writeFile(at: fileURL, content: line1 + line2Head, modificationDate: t1)

        let provider = ClaudeUsageProvider(
            projectsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { clock.now() }
        )

        // 第一次：第二行尚未完整，僅計入第一行
        let snap1 = try await provider.fetchUsage()
        #expect(snap1[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 20))

        // 第二次：補齊第二行內容但仍未換行 -> 立即計入 trailing，且只從 line1 結尾讀取
        source.clearReadCalls()
        let t2 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10, minute: 1)
        clock.set(t2)
        source.appendToFile(at: fileURL, content: line2Tail, modificationDate: t2)

        let snap2 = try await provider.fetchUsage()
        #expect(source.readCalls == [.init(url: fileURL, offset: UInt64(Data(line1.utf8).count))])
        #expect(snap2[0].todayTokens == TokenUsage(inputTokens: 140, outputTokens: 30))

        // 第三次：補上換行 -> 轉入 complete，不重複計數
        source.clearReadCalls()
        let t3 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10, minute: 2)
        clock.set(t3)
        source.appendToFile(at: fileURL, content: "\n", modificationDate: t3)

        let snap3 = try await provider.fetchUsage()
        #expect(source.readCalls == [.init(url: fileURL, offset: UInt64(Data(line1.utf8).count))])
        #expect(snap3[0].todayTokens == TokenUsage(inputTokens: 140, outputTokens: 30))
    }

    @Test func dayRolloverPrunesYesterdayRecords() async throws {
        let day1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 23, minute: 50)
        let clock = MutableClock(day1)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileURL = rootDir.appendingPathComponent("proj-a/session-1.jsonl")

        let day1Line = claudeLine(
            timestamp: "2026-12-10T23:45:00Z",
            sessionID: "sess-1",
            messageID: "m1",
            requestID: "r1",
            input: 200,
            output: 50
        ) + "\n"
        source.writeFile(at: fileURL, content: day1Line, modificationDate: day1)

        let provider = ClaudeUsageProvider(
            projectsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { clock.now() }
        )

        let snapDay1 = try await provider.fetchUsage()
        #expect(snapDay1[0].todayTokens == TokenUsage(inputTokens: 200, outputTokens: 50))

        // 跨到隔日 00:05（原檔案仍在 mtime 1 小時安全緩衝內，但昨日紀錄必須被清除）
        let day2 = makeUTCDate(year: 2026, month: 12, day: 11, hour: 0, minute: 5)
        clock.set(day2)
        let snapDay2Empty = try await provider.fetchUsage()
        #expect(snapDay2Empty[0].todayTokens == .zero)
        #expect(snapDay2Empty[0].sessionTokens.isEmpty)

        // 隔日新增一筆紀錄 -> 只計入隔日紀錄
        let day2Line = claudeLine(
            timestamp: "2026-12-11T00:06:00Z",
            sessionID: "sess-1",
            messageID: "m2",
            requestID: "r2",
            input: 30,
            output: 5
        ) + "\n"
        let day2Later = makeUTCDate(year: 2026, month: 12, day: 11, hour: 0, minute: 7)
        clock.set(day2Later)
        source.appendToFile(at: fileURL, content: day2Line, modificationDate: day2Later)

        let snapDay2 = try await provider.fetchUsage()
        #expect(snapDay2[0].todayTokens == TokenUsage(inputTokens: 30, outputTokens: 5))
    }

    @Test func deletedFileIsEvictedFromCache() async throws {
        let now = makeUTCDate(year: 2026, month: 12, day: 10, hour: 12)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileA = rootDir.appendingPathComponent("proj-a/a.jsonl")
        let fileB = rootDir.appendingPathComponent("proj-a/b.jsonl")

        source.writeFile(
            at: fileA,
            content: claudeLine(timestamp: "2026-12-10T11:00:00Z", sessionID: "a", messageID: "m1", requestID: "r1", input: 100, output: 10) + "\n",
            modificationDate: now
        )
        source.writeFile(
            at: fileB,
            content: claudeLine(timestamp: "2026-12-10T11:05:00Z", sessionID: "b", messageID: "m2", requestID: "r2", input: 200, output: 20) + "\n",
            modificationDate: now
        )

        let provider = ClaudeUsageProvider(
            projectsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { now }
        )

        let beforeDelete = try await provider.fetchUsage()
        #expect(beforeDelete[0].todayTokens == TokenUsage(inputTokens: 300, outputTokens: 30))

        source.removeFile(at: fileB)
        let afterDelete = try await provider.fetchUsage()
        #expect(afterDelete[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 10))
        #expect(afterDelete[0].sessionTokens["b"] == nil)
    }

    @Test func missingDirectoryReturnsUnknownTokenStatus() async throws {
        let now = makeUTCDate(year: 2026, month: 12, day: 10, hour: 12)
        let source = InMemoryUsageFileSource(directories: [])

        let provider = ClaudeUsageProvider(
            projectsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { now }
        )

        let snapshots = try await provider.fetchUsage()
        #expect(snapshots.count == 1)
        #expect(snapshots[0].tokenStatus == .unknown(reason: ClaudeUsageParser.projectsDirectoryNotFoundReason))
        #expect(snapshots[0].todayTokens == nil)
    }
}

// MARK: - CodexUsageProvider Tests

@Suite("CodexUsageProvider 增量快取與一致性驗證")
struct CodexUsageProviderTests {
    private let rootDir = URL(fileURLWithPath: "/virtual/codex/sessions", isDirectory: true)

    private func sessionMetaLine(timestamp: String, id: String) -> String {
        """
        {"timestamp":"\(timestamp)","type":"session_meta","payload":{"id":"\(id)"}}
        """
    }

    private func totalTokenCountLine(
        timestamp: String,
        input: Int,
        cachedInput: Int = 0,
        output: Int,
        fiveHourPercent: Double? = nil,
        fiveHourResetsAt: Double? = nil
    ) -> String {
        let rateLimitsFragment: String
        if let fiveHourPercent {
            let resetsPart = fiveHourResetsAt.map { ",\"resets_at\":\($0)" } ?? ""
            rateLimitsFragment = ",\"rate_limits\":{\"primary\":{\"used_percent\":\(fiveHourPercent),\"window_minutes\":300\(resetsPart)}}"
        } else {
            rateLimitsFragment = ""
        }
        return """
        {"timestamp":"\(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"total_token_usage":{"input_tokens":\(input),"cached_input_tokens":\(cachedInput),"output_tokens":\(output)}}\(rateLimitsFragment)}}
        """
    }

    private func lastOnlyTokenCountLine(
        timestamp: String,
        input: Int,
        output: Int
    ) -> String {
        """
        {"timestamp":"\(timestamp)","type":"event_msg","payload":{"type":"token_count","info":{"last_token_usage":{"input_tokens":\(input),"output_tokens":\(output)}}}}
        """
    }

    @Test func fileGrowthReadsOnlyAppendedBytesAndSkipsUnchangedFile() async throws {
        let t1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10)
        let clock = MutableClock(t1)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileURL = rootDir.appendingPathComponent("2026/12/10/rollout-2026-12-10T09-00-00-11111111-2222-3333-4444-555555555555.jsonl")

        let initialContent = sessionMetaLine(timestamp: "2026-12-10T09:00:00Z", id: "codex-sess-1") + "\n"
            + totalTokenCountLine(timestamp: "2026-12-10T09:30:00Z", input: 100, cachedInput: 20, output: 30) + "\n"
        source.writeFile(at: fileURL, content: initialContent, modificationDate: t1)

        let provider = CodexUsageProvider(
            sessionsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { clock.now() }
        )

        let snap1 = try await provider.fetchUsage()
        #expect(source.readCalls == [.init(url: fileURL, offset: 0)])
        #expect(snap1[0].todayTokens == TokenUsage(inputTokens: 80, outputTokens: 30, cacheReadTokens: 20))
        #expect(snap1[0].sessionTokens["codex-sess-1"] == TokenUsage(inputTokens: 80, outputTokens: 30, cacheReadTokens: 20))

        // 未變動：不應再讀檔
        source.clearReadCalls()
        _ = try await provider.fetchUsage()
        #expect(source.readCalls.isEmpty)

        // 檔案長大：只從前次換行位移讀新增部分
        let expectedOffset = UInt64(Data(initialContent.utf8).count)
        let appended = totalTokenCountLine(timestamp: "2026-12-10T10:15:00Z", input: 250, cachedInput: 50, output: 70) + "\n"
        let t2 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10, minute: 20)
        clock.set(t2)
        source.appendToFile(at: fileURL, content: appended, modificationDate: t2)

        let snap2 = try await provider.fetchUsage()
        #expect(source.readCalls == [.init(url: fileURL, offset: expectedOffset)])
        #expect(snap2[0].todayTokens == TokenUsage(inputTokens: 200, outputTokens: 70, cacheReadTokens: 50))
        #expect(snap2[0].sessionTokens["codex-sess-1"] == TokenUsage(inputTokens: 200, outputTokens: 70, cacheReadTokens: 50))
    }

    @Test func incompleteTrailingLineIsReparsedWhenCompleted() async throws {
        let t1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10)
        let clock = MutableClock(t1)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileURL = rootDir.appendingPathComponent("rollout-2026-12-10T09-00-00-aaaa.jsonl")

        let header = sessionMetaLine(timestamp: "2026-12-10T09:00:00Z", id: "sess-tail") + "\n"
            + totalTokenCountLine(timestamp: "2026-12-10T09:10:00Z", input: 100, output: 10) + "\n"
        let line2 = totalTokenCountLine(timestamp: "2026-12-10T09:20:00Z", input: 180, output: 25)
        let splitIndex = line2.index(line2.startIndex, offsetBy: 40)

        source.writeFile(at: fileURL, content: header + String(line2[..<splitIndex]), modificationDate: t1)

        let provider = CodexUsageProvider(
            sessionsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { clock.now() }
        )

        let snap1 = try await provider.fetchUsage()
        #expect(snap1[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 10))

        // 補齊後半段與換行
        source.clearReadCalls()
        let t2 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 10, minute: 5)
        clock.set(t2)
        source.appendToFile(at: fileURL, content: String(line2[splitIndex...]) + "\n", modificationDate: t2)

        let snap2 = try await provider.fetchUsage()
        #expect(source.readCalls == [.init(url: fileURL, offset: UInt64(Data(header.utf8).count))])
        #expect(snap2[0].todayTokens == TokenUsage(inputTokens: 180, outputTokens: 25))
    }

    @Test func dayRolloverUsesYesterdayTotalAsBaseline() async throws {
        let day1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 23, minute: 30)
        let clock = MutableClock(day1)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileURL = rootDir.appendingPathComponent("rollout-2026-12-10T23-00-00-midnight.jsonl")

        let day1Content = sessionMetaLine(timestamp: "2026-12-10T23:00:00Z", id: "sess-mid") + "\n"
            + totalTokenCountLine(timestamp: "2026-12-10T23:20:00Z", input: 300, cachedInput: 50, output: 40) + "\n"
        source.writeFile(at: fileURL, content: day1Content, modificationDate: day1)

        let provider = CodexUsageProvider(
            sessionsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { clock.now() }
        )

        let snapDay1 = try await provider.fetchUsage()
        #expect(snapDay1[0].todayTokens == TokenUsage(inputTokens: 250, outputTokens: 40, cacheReadTokens: 50))

        // 跨日但尚未有隔日事件 -> 今日 token 歸零，不顯示昨日數字
        let day2Early = makeUTCDate(year: 2026, month: 12, day: 11, hour: 0, minute: 5)
        clock.set(day2Early)
        let snapDay2Before = try await provider.fetchUsage()
        #expect(snapDay2Before[0].todayTokens == .zero)
        #expect(snapDay2Before[0].sessionTokens.isEmpty)

        // 隔日新增累計事件 -> 必須扣掉昨日最後累計基準（300 / 50 / 40）
        let day2Event = totalTokenCountLine(timestamp: "2026-12-11T00:10:00Z", input: 420, cachedInput: 70, output: 65) + "\n"
        let day2After = makeUTCDate(year: 2026, month: 12, day: 11, hour: 0, minute: 15)
        clock.set(day2After)
        source.appendToFile(at: fileURL, content: day2Event, modificationDate: day2After)

        let snapDay2After = try await provider.fetchUsage()
        // delta: input = 120, cached = 20 -> nonCached = 100, output = 25
        #expect(snapDay2After[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 25, cacheReadTokens: 20))
    }

    @Test func deletedFileIsEvictedFromCacheAndEmptyReturnsUnknown() async throws {
        let now = makeUTCDate(year: 2026, month: 12, day: 10, hour: 12)
        let source = InMemoryUsageFileSource(directories: [rootDir])
        let fileA = rootDir.appendingPathComponent("rollout-2026-12-10T10-00-00-a.jsonl")
        let fileB = rootDir.appendingPathComponent("rollout-2026-12-10T10-00-00-b.jsonl")

        source.writeFile(
            at: fileA,
            content: sessionMetaLine(timestamp: "2026-12-10T10:00:00Z", id: "a") + "\n"
                + totalTokenCountLine(timestamp: "2026-12-10T10:10:00Z", input: 100, output: 10) + "\n",
            modificationDate: now
        )
        source.writeFile(
            at: fileB,
            content: sessionMetaLine(timestamp: "2026-12-10T10:00:00Z", id: "b") + "\n"
                + totalTokenCountLine(timestamp: "2026-12-10T10:15:00Z", input: 200, output: 20) + "\n",
            modificationDate: now
        )

        let provider = CodexUsageProvider(
            sessionsDirectory: rootDir,
            fileSource: source,
            calendar: utcCalendar(),
            now: { now }
        )

        let both = try await provider.fetchUsage()
        #expect(both[0].todayTokens == TokenUsage(inputTokens: 300, outputTokens: 30))

        source.removeFile(at: fileB)
        let onlyA = try await provider.fetchUsage()
        #expect(onlyA[0].todayTokens == TokenUsage(inputTokens: 100, outputTokens: 10))
        #expect(onlyA[0].sessionTokens["b"] == nil)

        source.removeFile(at: fileA)
        let none = try await provider.fetchUsage()
        #expect(none[0].tokenStatus == .unknown(reason: CodexRolloutUsageParser.noSessionLogsReason))
    }

    @Test func incrementalReadingMatchesFullFileParsingAcrossMultipleStepsAndRollover() async throws {
        let cal = utcCalendar()
        let day1T1 = makeUTCDate(year: 2026, month: 12, day: 10, hour: 22, minute: 0)
        let clock = MutableClock(day1T1)
        let source = InMemoryUsageFileSource(directories: [rootDir])

        let file1 = rootDir.appendingPathComponent("2026/12/10/rollout-2026-12-10T21-00-00-019a1234-5678-7abc-def0-123456789abc.jsonl")
        let file2 = rootDir.appendingPathComponent("2026/12/10/rollout-2026-12-10T22-00-00-fallback.jsonl")
        let ignoredFile = rootDir.appendingPathComponent("2026/12/10/other-notes.jsonl")

        let futureReset = makeUTCDate(year: 2026, month: 12, day: 11, hour: 5, minute: 0).timeIntervalSince1970

        // 步驟 1：寫入初始內容（file1 帶 session_meta 與昨日事件，file2 只有 last_token_usage）
        source.writeFile(
            at: file1,
            content: sessionMetaLine(timestamp: "2026-12-10T21:00:00Z", id: "canon-1") + "\n"
                + totalTokenCountLine(timestamp: "2026-12-10T21:30:00Z", input: 500, cachedInput: 100, output: 80, fiveHourPercent: 25, fiveHourResetsAt: futureReset) + "\n",
            modificationDate: day1T1
        )
        source.writeFile(
            at: file2,
            content: lastOnlyTokenCountLine(timestamp: "2026-12-10T22:00:00Z", input: 40, output: 15) + "\n",
            modificationDate: day1T1
        )
        source.writeFile(
            at: ignoredFile,
            content: totalTokenCountLine(timestamp: "2026-12-10T22:00:00Z", input: 9999, output: 9999) + "\n",
            modificationDate: day1T1
        )

        let provider = CodexUsageProvider(
            sessionsDirectory: rootDir,
            fileSource: source,
            calendar: cal,
            now: { clock.now() }
        )

        func fullParseSnapshot(at evaluationTime: Date) -> UsageSnapshot {
            let urls = [file1, file2].filter { source.fileData(at: $0) != nil }
            let sessions = urls.map { url in
                CodexRolloutUsageParser.parseRolloutFile(
                    data: source.fileData(at: url)!,
                    fallbackSessionID: CodexRolloutUsageParser.fallbackSessionID(fromFilename: url.lastPathComponent),
                    now: evaluationTime,
                    calendar: cal
                )
            }
            return CodexRolloutUsageParser.buildSnapshot(
                from: sessions,
                hasRolloutFiles: !urls.isEmpty,
                updatedAt: evaluationTime
            )
        }

        let snap1 = try await provider.fetchUsage()[0]
        #expect(snap1 == fullParseSnapshot(at: day1T1))

        // 步驟 2：跨到隔日並追加半行 + 完整行
        let day2T1 = makeUTCDate(year: 2026, month: 12, day: 11, hour: 1, minute: 0)
        clock.set(day2T1)
        let partialLine = totalTokenCountLine(timestamp: "2026-12-11T00:45:00Z", input: 720, cachedInput: 140, output: 120, fiveHourPercent: 42, fiveHourResetsAt: futureReset)
        let cut = partialLine.index(partialLine.startIndex, offsetBy: 35)
        source.appendToFile(at: file1, content: String(partialLine[..<cut]), modificationDate: day2T1)
        source.appendToFile(
            at: file2,
            content: lastOnlyTokenCountLine(timestamp: "2026-12-11T00:50:00Z", input: 60, output: 20) + "\n",
            modificationDate: day2T1
        )

        let snap2 = try await provider.fetchUsage()[0]
        #expect(snap2 == fullParseSnapshot(at: day2T1))

        // 步驟 3：補齊 file1 後半行與換行，並再追加一筆事件
        let day2T2 = makeUTCDate(year: 2026, month: 12, day: 11, hour: 1, minute: 30)
        clock.set(day2T2)
        let extraLine = totalTokenCountLine(timestamp: "2026-12-11T01:20:00Z", input: 850, cachedInput: 170, output: 160, fiveHourPercent: 55, fiveHourResetsAt: futureReset) + "\n"
        source.appendToFile(at: file1, content: String(partialLine[cut...]) + "\n" + extraLine, modificationDate: day2T2)

        let snap3 = try await provider.fetchUsage()[0]
        #expect(snap3 == fullParseSnapshot(at: day2T2))
    }
}
