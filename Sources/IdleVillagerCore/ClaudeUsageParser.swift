import Foundation

/// 從 Claude Code 本機 JSONL 單一用量事件解析出的純值紀錄。
///
/// 僅保留允許的用量欄位（時間戳記、Session 識別碼、模型名稱、token 統計與去重鍵），
/// 不包含任何對話內容、Prompt、工具輸入輸出或帳號識別碼。
public struct ClaudeUsageRecord: Hashable, Sendable {
    public var timestamp: Date
    public var sessionID: String?
    public var model: String?
    public var tokens: TokenUsage
    /// 以 `message.id` 與 `requestId` 組合的去重鍵，用於排除同一筆 API 回應重複寫入的串流片段。
    public var deduplicationKey: String?

    public init(
        timestamp: Date,
        sessionID: String? = nil,
        model: String? = nil,
        tokens: TokenUsage,
        deduplicationKey: String? = nil
    ) {
        self.timestamp = timestamp
        self.sessionID = Self.normalizedOptional(sessionID)
        self.model = Self.normalizedOptional(model)
        self.tokens = tokens
        self.deduplicationKey = Self.normalizedOptional(deduplicationKey)
    }

    private static func normalizedOptional(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}

/// 單一 JSONL 文字或資料區塊的解析結果。
public struct ClaudeUsageParseResult: Hashable, Sendable {
    /// 成功解析出的用量紀錄。
    public var records: [ClaudeUsageRecord]
    /// 略過的損壞或不完整行數（不保留任何原始行文字）。
    public var malformedLineCount: Int

    public init(records: [ClaudeUsageRecord] = [], malformedLineCount: Int = 0) {
        self.records = records
        self.malformedLineCount = malformedLineCount
    }
}

/// 今日 Claude Code token 統計彙總結果。
public struct ClaudeDailyUsageSummary: Hashable, Sendable {
    /// 今日所有 Session 累計 token 數。
    public var todayTokens: TokenUsage
    /// 各 Session 的今日 token 小計（鍵為 Session ID）。
    public var sessionTokens: [String: TokenUsage]
    /// 納入統計的今日去重後紀錄筆數。
    public var recordCount: Int

    public init(
        todayTokens: TokenUsage = .zero,
        sessionTokens: [String: TokenUsage] = [:],
        recordCount: Int = 0
    ) {
        self.todayTokens = todayTokens
        self.sessionTokens = sessionTokens
        self.recordCount = recordCount
    }
}

/// Claude Code 本機 JSONL 用量解析與今日彙總純函式集合。
///
/// 嚴格遵守白名單反序列化原則：只定義 `timestamp`、`sessionId`／`session_id`、
/// `requestId`、`message.id`、`message.model` 與 `message.usage` 數值欄位，
/// 其餘欄位（包含對話內容與工具輸出）在解碼階段直接忽略，不會進入任何模型或錯誤訊息。
public enum ClaudeUsageParser {
    /// 本機沒有 5 小時與週額度快照時回報的預設 Unknown 原因。
    public static var missingQuotaReason: String {
        L10n.text(.usageClaudeMissingQuota)
    }

    /// 找不到 `~/.claude/projects` 目錄時回報的 Unknown 原因。
    public static var projectsDirectoryNotFoundReason: String {
        L10n.text(.usageClaudeProjectsDirNotFound)
    }

    private static let usageMarker = Data("\"usage\"".utf8)

    private struct RawLine: Decodable {
        let timestamp: String?
        let sessionId: String?
        let session_id: String?
        let requestId: String?
        let message: RawMessage?
    }

    private struct RawMessage: Decodable {
        let id: String?
        let model: String?
        let usage: RawUsage?
    }

    private struct RawUsage: Decodable {
        let input_tokens: Int?
        let output_tokens: Int?
        let cache_creation_input_tokens: Int?
        let cache_read_input_tokens: Int?
    }

    /// 解析整段 JSONL 字串。
    ///
    /// - Parameters:
    ///   - jsonl: 以換行分隔的 JSONL 文字。
    ///   - fallbackSessionID: 當行內缺少 `sessionId` 與 `session_id` 時使用的備援 Session ID（例如檔名）。
    public static func parse(jsonl: String, fallbackSessionID: String? = nil) -> ClaudeUsageParseResult {
        parse(data: Data(jsonl.utf8), fallbackSessionID: fallbackSessionID)
    }

    /// 解析整段 JSONL UTF-8 位元組資料。
    ///
    /// 直接以換行位元組切分，避免為大型紀錄檔建立整份字串複本；
    /// 損壞或不完整的行會計入 `malformedLineCount` 並安全略過，不記錄原始行內容。
    public static func parse(data: Data, fallbackSessionID: String? = nil) -> ClaudeUsageParseResult {
        guard !data.isEmpty else {
            return ClaudeUsageParseResult()
        }

        let decoder = JSONDecoder()
        let normalizedFallback = normalizedNonEmpty(fallbackSessionID)
        var records: [ClaudeUsageRecord] = []
        var malformedLineCount = 0

        var lineStart = data.startIndex
        let end = data.endIndex

        while lineStart < end {
            let lineEnd = data[lineStart..<end].firstIndex(of: 0x0A) ?? end
            processLine(
                data[lineStart..<lineEnd],
                decoder: decoder,
                fallbackSessionID: normalizedFallback,
                records: &records,
                malformedLineCount: &malformedLineCount
            )
            lineStart = lineEnd < end ? data.index(after: lineEnd) : end
        }

        return ClaudeUsageParseResult(records: records, malformedLineCount: malformedLineCount)
    }

    /// 彙總指定日期（依 `calendar` 所在時區的當日 00:00 至隔日 00:00）的今日 token 與每 Session token。
    ///
    /// 具備相同 `deduplicationKey`（`message.id` + `requestId`）的串流重複紀錄只計入一次，
    /// 行為與 `ccusage` 的去重規則一致。
    public static func aggregateToday(
        records: [ClaudeUsageRecord],
        now: Date,
        calendar: Calendar = .current
    ) -> ClaudeDailyUsageSummary {
        let startOfDay = calendar.startOfDay(for: now)
        guard let endOfDay = calendar.date(byAdding: .day, value: 1, to: startOfDay) else {
            return ClaudeDailyUsageSummary()
        }

        var todayTokens = TokenUsage.zero
        var sessionTokens: [String: TokenUsage] = [:]
        var seenKeys: Set<String> = []
        var recordCount = 0

        for record in records {
            guard record.timestamp >= startOfDay, record.timestamp < endOfDay else {
                continue
            }

            if let key = record.deduplicationKey {
                if !seenKeys.insert(key).inserted {
                    continue
                }
            }

            todayTokens = todayTokens + record.tokens
            if let sessionID = record.sessionID, !sessionID.isEmpty {
                sessionTokens[sessionID] = (sessionTokens[sessionID] ?? .zero) + record.tokens
            }
            recordCount += 1
        }

        return ClaudeDailyUsageSummary(
            todayTokens: todayTokens,
            sessionTokens: sessionTokens,
            recordCount: recordCount
        )
    }

    /// 由今日 token 彙總與可選的 statusline 額度評估結果建立 `UsageSnapshot`。
    ///
    /// 若提供 `quotaResult`，則以其中的 `fiveHour`、`weekly` 與 `quotaStatus` 填入；
    /// 未提供時 `fiveHour` 與 `weekly` 為 `nil`、`quotaStatus` 為 `.unknown(reason:)`，絕不以 0% 代替額度。
    public static func makeSnapshot(
        from summary: ClaudeDailyUsageSummary,
        updatedAt: Date,
        quotaResult: ClaudeStatusLineQuotaResult? = nil,
        quotaUnavailableReason: String? = nil
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: .claude,
            modelGroup: nil,
            fiveHour: quotaResult?.fiveHour,
            weekly: quotaResult?.weekly,
            todayTokens: summary.todayTokens,
            sessionTokens: summary.sessionTokens,
            updatedAt: updatedAt,
            quotaStatus: quotaResult?.quotaStatus ?? .unknown(reason: quotaUnavailableReason ?? missingQuotaReason),
            tokenStatus: .ok
        )
    }

    /// 方便將增量讀取的原始資料切分為「已以換行結尾的完整區段」與「尚未換行的尾部區段」。
    ///
    /// 回傳的 `completeByteCount` 是最後一個 `\n`（含）之前的位元組長度；
    /// 若整段資料都不含 `\n`，`completeByteCount` 為 0。
    public static func splitAtLastNewline(_ data: Data) -> (complete: Data, trailing: Data, completeByteCount: Int) {
        guard let lastNewlineIndex = data.lastIndex(of: 0x0A) else {
            return (Data(), data, 0)
        }
        let splitIndex = data.index(after: lastNewlineIndex)
        let complete = Data(data[data.startIndex..<splitIndex])
        let trailing = Data(data[splitIndex..<data.endIndex])
        return (complete, trailing, complete.count)
    }

    private static func processLine(
        _ slice: Data.SubSequence,
        decoder: JSONDecoder,
        fallbackSessionID: String?,
        records: inout [ClaudeUsageRecord],
        malformedLineCount: inout Int
    ) {
        let trimmed = trimASCIIWhitespace(slice)
        guard !trimmed.isEmpty else { return }

        guard trimmed.first == 0x7B, trimmed.last == 0x7D else {
            malformedLineCount += 1
            return
        }

        // 快速略過不含 "usage" 鍵的非用量事件（例如純對話或進度紀錄），避免無謂解碼。
        guard trimmed.range(of: usageMarker) != nil else {
            return
        }

        guard let raw = try? decoder.decode(RawLine.self, from: trimmed) else {
            malformedLineCount += 1
            return
        }

        guard let rawUsage = raw.message?.usage else {
            return
        }

        guard let timestampString = raw.timestamp, let timestamp = parseISO8601Date(timestampString) else {
            return
        }

        let tokens = TokenUsage(
            inputTokens: rawUsage.input_tokens ?? 0,
            outputTokens: rawUsage.output_tokens ?? 0,
            cacheCreationTokens: rawUsage.cache_creation_input_tokens ?? 0,
            cacheReadTokens: rawUsage.cache_read_input_tokens ?? 0
        )

        let sessionID = normalizedNonEmpty(raw.sessionId)
            ?? normalizedNonEmpty(raw.session_id)
            ?? fallbackSessionID

        let dedupKey: String?
        if let messageID = normalizedNonEmpty(raw.message?.id),
           let requestID = normalizedNonEmpty(raw.requestId)
        {
            dedupKey = "\(messageID):\(requestID)"
        } else {
            dedupKey = nil
        }

        records.append(
            ClaudeUsageRecord(
                timestamp: timestamp,
                sessionID: sessionID,
                model: raw.message?.model,
                tokens: tokens,
                deduplicationKey: dedupKey
            )
        )
    }

    private static func trimASCIIWhitespace(_ slice: Data.SubSequence) -> Data.SubSequence {
        var start = slice.startIndex
        var end = slice.endIndex

        while start < end, isASCIIWhitespace(slice[start]) {
            start = slice.index(after: start)
        }
        while end > start {
            let prev = slice.index(before: end)
            if isASCIIWhitespace(slice[prev]) {
                end = prev
            } else {
                break
            }
        }
        return slice[start..<end]
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
    }

    private static func normalizedNonEmpty(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func parseISO8601Date(_ value: String) -> Date? {
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(value) {
            return date
        }
        if let date = try? Date.ISO8601FormatStyle(includingFractionalSeconds: false).parse(value) {
            return date
        }
        return nil
    }
}
