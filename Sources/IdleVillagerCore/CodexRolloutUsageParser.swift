import Foundation

/// Parsed today-token result for a single Codex rollout JSONL file.
public struct CodexRolloutSessionUsage: Hashable, Sendable {
    /// Canonical session ID from `session_meta.payload.id`, or a filename-derived fallback.
    public var sessionID: String
    /// Tokens consumed on the evaluated calendar day; `nil` if no `token_count` event occurred today.
    public var todayTokens: TokenUsage?
    /// Whether the rollout contained at least one `token_count` event with non-null usage info (any date).
    public var hasTokenCountEvents: Bool
    /// Timestamp of the latest valid `token_count` event in the rollout, if any.
    public var latestEventTimestamp: Date?
    /// Latest `rate_limits` seen in this rollout (any date), with the event timestamp.
    public var latestRateLimits: CodexRateLimits?

    public init(
        sessionID: String,
        todayTokens: TokenUsage? = nil,
        hasTokenCountEvents: Bool = false,
        latestEventTimestamp: Date? = nil,
        latestRateLimits: CodexRateLimits? = nil
    ) {
        self.sessionID = sessionID
        self.todayTokens = todayTokens
        self.hasTokenCountEvents = hasTokenCountEvents
        self.latestEventTimestamp = latestEventTimestamp
        self.latestRateLimits = latestRateLimits
    }
}

/// Quota windows reported by Codex in `token_count.rate_limits` (`primary` / `secondary`).
/// Only `used_percent`, `window_minutes` and `resets_at` are decoded; account and plan fields are ignored.
public struct CodexRateLimits: Hashable, Sendable {
    public struct Window: Hashable, Sendable {
        public var usedPercent: Double
        public var windowMinutes: Int
        public var resetsAt: Date?

        public init(usedPercent: Double, windowMinutes: Int, resetsAt: Date?) {
            self.usedPercent = usedPercent
            self.windowMinutes = windowMinutes
            self.resetsAt = resetsAt
        }
    }

    public static let fiveHourMinutes = 300
    public static let weeklyMinutes = 10_080
    public static let monthlyMinutes = 43_200

    public var observedAt: Date
    public var windows: [Window]

    public init(observedAt: Date, windows: [Window]) {
        self.observedAt = observedAt
        self.windows = windows
    }

    /// Maps windows by duration. Unknown durations are ignored; windows whose reset time has passed
    /// are dropped because the reported percentage no longer applies.
    func quotaWindows(at now: Date) -> (fiveHour: QuotaWindow?, weekly: QuotaWindow?, monthly: QuotaWindow?) {
        var result: (fiveHour: QuotaWindow?, weekly: QuotaWindow?, monthly: QuotaWindow?) = (nil, nil, nil)
        for window in windows {
            if let resetsAt = window.resetsAt, resetsAt <= now { continue }
            guard let percent = UsagePercent(used: window.usedPercent) else { continue }
            let quota = QuotaWindow(usedPercent: percent, resetsAt: window.resetsAt)
            switch window.windowMinutes {
            case Self.fiveHourMinutes: result.fiveHour = quota
            case Self.weeklyMinutes: result.weekly = quota
            case Self.monthlyMinutes: result.monthly = quota
            default: continue
            }
        }
        return result
    }
}

/// Pure parser and aggregator for Codex rollout JSONL files (`~/.codex/sessions/**/rollout-*.jsonl`).
///
/// Privacy boundary:
/// - Only decodes `session_meta.payload.id` (for per-session attribution) and
///   `event_msg` records where `payload.type == "token_count"`.
/// - All other record types (`response_item`, `compacted`, `turn_context`, other `event_msg` subtypes)
///   are skipped without decoding their payloads.
/// - Never logs or retains raw JSONL lines, prompts, conversation content, or credentials.
///
/// Format reference:
/// - `openai/codex` (`codex-rs/protocol` & `codex-rs/rollout`): `RolloutLine`, `RolloutItem`,
///   `SessionMetaLine`, `TokenCountEvent`, `TokenUsageInfo`, `TokenUsage`.
/// - `codex-cli 0.155.1` generated schema (`v2/ThreadTokenUsageUpdatedNotification.json`).
public enum CodexRolloutUsageParser {
    /// Unknown reason when no rollout files are present under `~/.codex/sessions`.
    public static var noSessionLogsReason: String { L10n.text(.usageCodexNoSessionLogs) }
    /// Unknown reason when rollout files exist but none contain `token_count` events.
    public static var noTokenCountEventsReason: String { L10n.text(.usageCodexNoTokenCountEvents) }
    /// Unknown reason while 5h/weekly quota windows are not yet integrated (#75).
    public static var quotaNotIntegratedReason: String { L10n.text(.usageCodexQuotaNotIntegrated) }

    /// Parses a single Codex rollout JSONL file and computes its today-only token consumption.
    ///
    /// For sessions spanning midnight, today's consumption is computed as the delta between the
    /// latest `total_token_usage` on `now`'s calendar day and the latest `total_token_usage` before
    /// `startOfDay(for: now)`. If a session has only `last_token_usage` without `total_token_usage`,
    /// today's `last_token_usage` entries are summed as a fallback.
    public static func parseRolloutFile(
        data: Data,
        fallbackSessionID: String,
        now: Date,
        calendar: Calendar = .current
    ) -> CodexRolloutSessionUsage {
        guard !data.isEmpty else {
            return CodexRolloutSessionUsage(sessionID: fallbackSessionID)
        }

        var accumulator = CodexRolloutAccumulator()
        accumulator.append(data: data)
        return accumulator.buildSessionUsage(
            fallbackSessionID: fallbackSessionID,
            now: now,
            calendar: calendar
        )
    }

    /// Aggregates parsed rollout sessions into a single Codex `UsageSnapshot`.
    ///
    /// Quota windows come from the latest `token_count.rate_limits` across all rollouts, mapped by
    /// `window_minutes` (300 = 5h, 10080 = weekly, 43200 = 30 days). Without any usable window,
    /// `quotaStatus` is `.unknown(reason:)`.
    public static func buildSnapshot(
        from sessions: [CodexRolloutSessionUsage],
        hasRolloutFiles: Bool,
        updatedAt: Date
    ) -> UsageSnapshot {
        guard hasRolloutFiles else {
            return UsageSnapshot.unknown(
                provider: .codex,
                reason: noSessionLogsReason,
                updatedAt: updatedAt
            )
        }

        let anyTokenCountEvents = sessions.contains(where: \.hasTokenCountEvents)
        guard anyTokenCountEvents else {
            return UsageSnapshot.unknown(
                provider: .codex,
                reason: noTokenCountEventsReason,
                updatedAt: updatedAt
            )
        }

        var totalToday = TokenUsage.zero
        var sessionTokens: [String: TokenUsage] = [:]

        for session in sessions {
            guard let tokens = session.todayTokens else { continue }
            totalToday = totalToday + tokens
            if let existing = sessionTokens[session.sessionID] {
                sessionTokens[session.sessionID] = existing + tokens
            } else {
                sessionTokens[session.sessionID] = tokens
            }
        }

        let latestLimits = sessions.compactMap(\.latestRateLimits).max { $0.observedAt < $1.observedAt }
        let windows = latestLimits?.quotaWindows(at: updatedAt)
        let hasQuota = windows.map { $0.fiveHour != nil || $0.weekly != nil || $0.monthly != nil } ?? false

        return UsageSnapshot(
            provider: .codex,
            modelGroup: nil,
            fiveHour: windows?.fiveHour,
            weekly: windows?.weekly,
            monthly: windows?.monthly,
            todayTokens: totalToday,
            sessionTokens: sessionTokens,
            updatedAt: updatedAt,
            quotaStatus: hasQuota ? .ok : .unknown(reason: quotaNotIntegratedReason),
            tokenStatus: .ok
        )
    }

    /// Extracts a fallback session identifier from a rollout filename such as
    /// `rollout-2026-12-10T09-00-00-019a1234-5678-7abc-def0-123456789abc.jsonl`.
    public static func fallbackSessionID(fromFilename filename: String) -> String {
        var stem = filename
        if stem.hasSuffix(".jsonl") {
            stem.removeLast(".jsonl".count)
        }
        // Standard rollout filename: rollout-YYYY-MM-DDTHH-MM-SS-<uuid>
        // UUID is 36 characters (8-4-4-4-12 hex digits separated by hyphens).
        if stem.count > 37 {
            let suffixStart = stem.index(stem.endIndex, offsetBy: -36)
            let candidate = String(stem[suffixStart...])
            let separatorIndex = stem.index(before: suffixStart)
            if stem[separatorIndex] == "-", UUID(uuidString: candidate) != nil {
                return candidate
            }
        }
        return stem.isEmpty ? filename : stem
    }

    /// Parses RFC 3339 / ISO 8601 UTC timestamps with or without fractional seconds
    /// (including microsecond and nanosecond precision).
    static func parseISO8601Timestamp(_ raw: String) -> Date? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let fractionalStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        if let parsed = try? fractionalStyle.parse(trimmed) {
            return parsed
        }
        let wholeSecondStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: false)
        if let parsed = try? wholeSecondStyle.parse(trimmed) {
            return parsed
        }
        return nil
    }

    fileprivate static func trimLineWhitespace(_ slice: Data.SubSequence) -> Data.SubSequence {
        var start = slice.startIndex
        var end = slice.endIndex
        while start < end, isASCIIWhitespace(slice[start]) {
            start = slice.index(after: start)
        }
        while end > start, isASCIIWhitespace(slice[slice.index(before: end)]) {
            end = slice.index(before: end)
        }
        return slice[start..<end]
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0D || byte == 0x0A
    }
}

// MARK: - Strict Allowlist Wire Models (Private)

private struct RawRolloutLine: Decodable {
    enum CodingKeys: String, CodingKey {
        case timestamp
        case type
        case payload
    }

    let timestamp: String?
    let sessionID: String?
    let tokenUsageInfo: RawTokenUsageInfo?
    let rateLimits: RawRateLimits?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.timestamp = try container.decodeIfPresent(String.self, forKey: .timestamp)
        let lineType = try container.decodeIfPresent(String.self, forKey: .type)

        switch lineType {
        case "session_meta":
            let meta = try container.decodeIfPresent(RawSessionMetaPayload.self, forKey: .payload)
            self.sessionID = meta?.id
            self.tokenUsageInfo = nil
            self.rateLimits = nil
        case "event_msg":
            let event = try container.decodeIfPresent(RawEventMsgPayload.self, forKey: .payload)
            self.sessionID = nil
            if event?.type == "token_count" {
                self.tokenUsageInfo = event?.info
                self.rateLimits = event?.rateLimits
            } else {
                self.tokenUsageInfo = nil
                self.rateLimits = nil
            }
        default:
            // Do not decode payload for response_item, compacted, turn_context, etc.
            self.sessionID = nil
            self.tokenUsageInfo = nil
            self.rateLimits = nil
        }
    }
}

private struct RawSessionMetaPayload: Decodable {
    let id: String?
}

private struct RawEventMsgPayload: Decodable {
    enum CodingKeys: String, CodingKey {
        case type
        case info
        case rateLimits = "rate_limits"
    }

    let type: String?
    let info: RawTokenUsageInfo?
    let rateLimits: RawRateLimits?

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.type = try container.decodeIfPresent(String.self, forKey: .type)
        self.info = try container.decodeIfPresent(RawTokenUsageInfo.self, forKey: .info)
        // 格式異常的 rate_limits 不能讓整行的 token 統計失效。
        self.rateLimits = try? container.decodeIfPresent(RawRateLimits.self, forKey: .rateLimits)
    }
}

/// Whitelist decoder for `rate_limits`: only `primary` / `secondary` windows; plan and account fields are skipped.
private struct RawRateLimits: Decodable {
    let primary: RawRateLimitWindow?
    let secondary: RawRateLimitWindow?
}

private struct RawRateLimitWindow: Decodable {
    enum CodingKeys: String, CodingKey {
        case usedPercent = "used_percent"
        case windowMinutes = "window_minutes"
        case resetsAt = "resets_at"
    }

    let usedPercent: Double?
    let windowMinutes: Int?
    let resetsAt: Double?

    var window: CodexRateLimits.Window? {
        guard let usedPercent, let windowMinutes else { return nil }
        return CodexRateLimits.Window(
            usedPercent: usedPercent,
            windowMinutes: windowMinutes,
            resetsAt: resetsAt.map { Date(timeIntervalSince1970: $0) }
        )
    }
}

private struct RawTokenUsageInfo: Decodable {
    enum CodingKeys: String, CodingKey {
        case totalTokenUsage = "total_token_usage"
        case lastTokenUsage = "last_token_usage"
    }

    let totalTokenUsage: RawTokenUsageFields?
    let lastTokenUsage: RawTokenUsageFields?
}

private struct RawTokenUsageFields: Decodable {
    enum CodingKeys: String, CodingKey {
        case inputTokens = "input_tokens"
        case cachedInputTokens = "cached_input_tokens"
        case cacheWriteInputTokens = "cache_write_input_tokens"
        case outputTokens = "output_tokens"
    }

    let inputTokens: Int?
    let cachedInputTokens: Int?
    let cacheWriteInputTokens: Int?
    let outputTokens: Int?

    var normalized: RawTokenCount? {
        guard inputTokens != nil || cachedInputTokens != nil || cacheWriteInputTokens != nil || outputTokens != nil else {
            return nil
        }
        return RawTokenCount(
            inputTokens: max(0, inputTokens ?? 0),
            cachedInputTokens: max(0, cachedInputTokens ?? 0),
            cacheWriteInputTokens: max(0, cacheWriteInputTokens ?? 0),
            outputTokens: max(0, outputTokens ?? 0)
        )
    }
}

/// Raw Codex token counters before converting to `IdleVillagerCore.TokenUsage`.
///
/// In OpenAI/Codex `TokenUsage`, `input_tokens` includes `cached_input_tokens` (and any
/// `cache_write_input_tokens`), and `output_tokens` includes `reasoning_output_tokens`,
/// so `total_tokens == input_tokens + output_tokens`.
private struct RawTokenCount: Hashable, Sendable {
    var inputTokens: Int
    var cachedInputTokens: Int
    var cacheWriteInputTokens: Int
    var outputTokens: Int

    static let zero = RawTokenCount(
        inputTokens: 0,
        cachedInputTokens: 0,
        cacheWriteInputTokens: 0,
        outputTokens: 0
    )

    static func + (lhs: RawTokenCount, rhs: RawTokenCount) -> RawTokenCount {
        RawTokenCount(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            cachedInputTokens: lhs.cachedInputTokens + rhs.cachedInputTokens,
            cacheWriteInputTokens: lhs.cacheWriteInputTokens + rhs.cacheWriteInputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens
        )
    }

    /// Computes today's incremental counters from a cumulative total and a pre-midnight baseline.
    /// If the cumulative counters appear to have reset (smaller than baseline), falls back to `self`.
    func delta(since baseline: RawTokenCount) -> RawTokenCount {
        guard inputTokens >= baseline.inputTokens, outputTokens >= baseline.outputTokens else {
            return self
        }
        return RawTokenCount(
            inputTokens: inputTokens - baseline.inputTokens,
            cachedInputTokens: max(0, cachedInputTokens - baseline.cachedInputTokens),
            cacheWriteInputTokens: max(0, cacheWriteInputTokens - baseline.cacheWriteInputTokens),
            outputTokens: outputTokens - baseline.outputTokens
        )
    }

    /// Converts Codex's inclusive `input_tokens` representation into `IdleVillagerCore.TokenUsage`,
    /// where `totalTokens == inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens`.
    func toTokenUsage() -> TokenUsage {
        let nonCachedInput = max(0, inputTokens - cachedInputTokens - cacheWriteInputTokens)
        return TokenUsage(
            inputTokens: nonCachedInput,
            outputTokens: outputTokens,
            cacheCreationTokens: cacheWriteInputTokens,
            cacheReadTokens: cachedInputTokens
        )
    }
}

// MARK: - Incremental Rollout Accumulator (Internal)

/// 增量解析單一 Codex rollout 檔的純值累加器。
///
/// 僅保留白名單解析後的數值事件、Session ID 與最新額度視窗，不留存任何原始 JSONL 位元組或對話文字；
/// 支援分段 `append(data:)`、與尾部區段合併（`merged(with:)`）以及跨日壓縮（`pruneBefore(dayStart:)`），
/// 產出結果與整份呼叫 `CodexRolloutUsageParser.parseRolloutFile` 完全一致。
struct CodexRolloutAccumulator: Sendable {
    private struct TokenEvent: Sendable {
        var timestamp: Date
        var totalUsage: RawTokenCount?
        var lastUsage: RawTokenCount?
    }

    private var sessionID: String?
    private var hasTokenCountEvents = false
    private var latestEventTimestamp: Date?
    private var latestRateLimits: CodexRateLimits?
    private var tokenEvents: [TokenEvent] = []

    mutating func append(data: Data) {
        guard !data.isEmpty else { return }

        let decoder = JSONDecoder()
        var lineStart = data.startIndex
        while lineStart < data.endIndex {
            let lineEnd = data[lineStart...].firstIndex(of: 0x0A) ?? data.endIndex
            let lineSlice = CodexRolloutUsageParser.trimLineWhitespace(data[lineStart..<lineEnd])
            lineStart = lineEnd < data.endIndex ? data.index(after: lineEnd) : data.endIndex

            guard !lineSlice.isEmpty else { continue }
            guard let line = try? decoder.decode(RawRolloutLine.self, from: Data(lineSlice)) else {
                continue
            }

            if sessionID == nil,
               let candidateID = line.sessionID?.trimmingCharacters(in: .whitespacesAndNewlines),
               !candidateID.isEmpty
            {
                sessionID = candidateID
            }

            if let raw = line.rateLimits,
               let timestampString = line.timestamp,
               let timestamp = CodexRolloutUsageParser.parseISO8601Timestamp(timestampString),
               latestRateLimits.map({ timestamp >= $0.observedAt }) ?? true
            {
                let windows = [raw.primary, raw.secondary].compactMap { $0?.window }
                if !windows.isEmpty {
                    latestRateLimits = CodexRateLimits(observedAt: timestamp, windows: windows)
                }
            }

            guard let info = line.tokenUsageInfo,
                  let timestampString = line.timestamp,
                  let timestamp = CodexRolloutUsageParser.parseISO8601Timestamp(timestampString)
            else {
                continue
            }

            let totalUsage = info.totalTokenUsage?.normalized
            let lastUsage = info.lastTokenUsage?.normalized
            guard totalUsage != nil || lastUsage != nil else { continue }

            hasTokenCountEvents = true
            if let existingLatest = latestEventTimestamp {
                if timestamp >= existingLatest {
                    latestEventTimestamp = timestamp
                }
            } else {
                latestEventTimestamp = timestamp
            }

            tokenEvents.append(
                TokenEvent(timestamp: timestamp, totalUsage: totalUsage, lastUsage: lastUsage)
            )
        }
    }

    /// 跨日時將 `dayStart` 之前的事件壓縮為單一最新的累計基準點（`totalUsage`），保留當日以後的事件。
    mutating func pruneBefore(dayStart: Date) {
        var latestBaseline: TokenEvent?
        var remaining: [TokenEvent] = []
        remaining.reserveCapacity(tokenEvents.count)

        for event in tokenEvents {
            if event.timestamp < dayStart {
                if let totalUsage = event.totalUsage {
                    if let existing = latestBaseline {
                        if event.timestamp >= existing.timestamp {
                            latestBaseline = TokenEvent(
                                timestamp: event.timestamp,
                                totalUsage: totalUsage,
                                lastUsage: nil
                            )
                        }
                    } else {
                        latestBaseline = TokenEvent(
                            timestamp: event.timestamp,
                            totalUsage: totalUsage,
                            lastUsage: nil
                        )
                    }
                }
            } else {
                remaining.append(event)
            }
        }

        if let latestBaseline {
            tokenEvents = [latestBaseline] + remaining
        } else {
            tokenEvents = remaining
        }
    }

    func merged(with trailing: CodexRolloutAccumulator?) -> CodexRolloutAccumulator {
        guard let trailing else { return self }
        var combined = self
        if combined.sessionID == nil {
            combined.sessionID = trailing.sessionID
        }
        combined.hasTokenCountEvents = combined.hasTokenCountEvents || trailing.hasTokenCountEvents
        if let trailingLatest = trailing.latestEventTimestamp {
            if let existing = combined.latestEventTimestamp {
                if trailingLatest >= existing {
                    combined.latestEventTimestamp = trailingLatest
                }
            } else {
                combined.latestEventTimestamp = trailingLatest
            }
        }
        if let trailingLimits = trailing.latestRateLimits {
            if let existing = combined.latestRateLimits {
                if trailingLimits.observedAt >= existing.observedAt {
                    combined.latestRateLimits = trailingLimits
                }
            } else {
                combined.latestRateLimits = trailingLimits
            }
        }
        combined.tokenEvents.append(contentsOf: trailing.tokenEvents)
        return combined
    }

    func buildSessionUsage(
        fallbackSessionID: String,
        now: Date,
        calendar: Calendar
    ) -> CodexRolloutSessionUsage {
        let startOfToday = calendar.startOfDay(for: now)

        var baselineBeforeToday: (timestamp: Date, usage: RawTokenCount)?
        var latestTodayTotal: (timestamp: Date, usage: RawTokenCount)?
        var fallbackTodayLastSum = RawTokenCount.zero
        var hasTodayEvent = false

        for event in tokenEvents {
            if event.timestamp < startOfToday {
                if let totalUsage = event.totalUsage {
                    if let existing = baselineBeforeToday {
                        if event.timestamp >= existing.timestamp {
                            baselineBeforeToday = (event.timestamp, totalUsage)
                        }
                    } else {
                        baselineBeforeToday = (event.timestamp, totalUsage)
                    }
                }
            } else if calendar.isDate(event.timestamp, inSameDayAs: now) {
                hasTodayEvent = true
                if let totalUsage = event.totalUsage {
                    if let existing = latestTodayTotal {
                        if event.timestamp >= existing.timestamp {
                            latestTodayTotal = (event.timestamp, totalUsage)
                        }
                    } else {
                        latestTodayTotal = (event.timestamp, totalUsage)
                    }
                } else if let lastUsage = event.lastUsage {
                    fallbackTodayLastSum = fallbackTodayLastSum + lastUsage
                }
            }
        }

        let resolvedID = sessionID ?? fallbackSessionID
        let todayTokens: TokenUsage?
        if !hasTodayEvent {
            todayTokens = nil
        } else if let latestTotal = latestTodayTotal?.usage {
            if let baseline = baselineBeforeToday?.usage {
                todayTokens = latestTotal.delta(since: baseline).toTokenUsage()
            } else {
                todayTokens = latestTotal.toTokenUsage()
            }
        } else {
            todayTokens = fallbackTodayLastSum.toTokenUsage()
        }

        return CodexRolloutSessionUsage(
            sessionID: resolvedID,
            todayTokens: todayTokens,
            hasTokenCountEvents: hasTokenCountEvents,
            latestEventTimestamp: latestEventTimestamp,
            latestRateLimits: latestRateLimits
        )
    }
}
