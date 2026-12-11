import Foundation

/// 用量資料來源的識別碼。
public enum UsageProviderID: String, CaseIterable, Hashable, Sendable, Codable {
    case claude
    case agy
    case codex

    /// 在彙整清單與介面中的固定排序名次（Claude Code、agy、Codex）。
    public var displayOrder: Int {
        switch self {
        case .claude: 0
        case .agy: 1
        case .codex: 2
        }
    }
}

/// 統一以「已用百分比」（0...100）表示的用量百分比。
///
/// 全 App 統一使用已用 %；若來源回傳剩餘比例（例如 agy 的 `remaining_fraction`），
/// 必須在進入 Core 時即以 `UsagePercent.fromRemainingFraction(_:)` 轉換。
public struct UsagePercent: Hashable, Sendable, Codable, Comparable {
    /// 已用百分比，範圍 0.0...100.0。
    public let used: Double

    /// 四捨五入後的整數已用百分比（0...100），供選單列與 Popover 顯示。
    public var rounded: Int { Int(used.rounded()) }

    /// 以已用百分比（0...100）建立；超出範圍時裁切至 0...100。非有限值（NaN、無窮大）回傳 nil。
    public init?(used: Double) {
        guard used.isFinite else { return nil }
        self.used = min(max(used, 0), 100)
    }

    /// 以已用比例（0.0...1.0）建立；超出範圍時裁切至 0.0...1.0。非有限值回傳 nil。
    public static func fromUsedFraction(_ fraction: Double) -> UsagePercent? {
        guard fraction.isFinite else { return nil }
        let clamped = min(max(fraction, 0), 1)
        return UsagePercent(used: clamped * 100)
    }

    /// 以剩餘比例（0.0...1.0，例如 agy 的 `remaining_fraction`）轉換為已用百分比。
    ///
    /// `1.0` 剩餘轉為 `0%` 已用，`0.0` 剩餘轉為 `100%` 已用；超出範圍時裁切至 0.0...1.0。非有限值回傳 nil。
    public static func fromRemainingFraction(_ remainingFraction: Double) -> UsagePercent? {
        guard remainingFraction.isFinite else { return nil }
        let clamped = min(max(remainingFraction, 0), 1)
        return UsagePercent(used: (1 - clamped) * 100)
    }

    public static func < (lhs: UsagePercent, rhs: UsagePercent) -> Bool {
        lhs.used < rhs.used
    }
}

/// 單一額度窗口（例如 5 小時窗口或週窗口）的用量與重置時間。
///
/// `resetsAt` 為 nil 代表「無 reset 資訊」（例如尚未使用、剩餘 100% 時來源不提供 reset 時間），
/// 這是正常狀態，不是錯誤。
public struct QuotaWindow: Hashable, Sendable, Codable {
    /// 該窗口的已用百分比（0...100）。
    public var usedPercent: UsagePercent
    /// 該窗口的重置時間；nil 表示無 reset 資訊（非錯誤）。
    public var resetsAt: Date?

    public init(usedPercent: UsagePercent, resetsAt: Date? = nil) {
        self.usedPercent = usedPercent
        self.resetsAt = resetsAt
    }

    /// 是否有重置時間資訊。
    public var hasResetInfo: Bool { resetsAt != nil }

    /// 距離重置還剩多少秒。無 reset 資訊時回傳 nil；已超過重置時間時回傳 0。
    public func timeUntilReset(at now: Date) -> TimeInterval? {
        guard let resetsAt else { return nil }
        return max(0, resetsAt.timeIntervalSince(now))
    }

    /// 重置時間是否已過（`resetsAt <= now`）。無 reset 資訊時回傳 false。
    public func isResetPassed(at now: Date) -> Bool {
        guard let resetsAt else { return false }
        return resetsAt <= now
    }
}

/// 單一範圍（今日或單一 Session）的 token 統計。第一版不包含成本金額。
public struct TokenUsage: Hashable, Sendable, Codable {
    public var inputTokens: Int
    public var outputTokens: Int
    public var cacheCreationTokens: Int
    public var cacheReadTokens: Int

    /// 總 token 數（四項加總）。
    public var totalTokens: Int {
        inputTokens + outputTokens + cacheCreationTokens + cacheReadTokens
    }

    public init(
        inputTokens: Int = 0,
        outputTokens: Int = 0,
        cacheCreationTokens: Int = 0,
        cacheReadTokens: Int = 0
    ) {
        self.inputTokens = max(0, inputTokens)
        self.outputTokens = max(0, outputTokens)
        self.cacheCreationTokens = max(0, cacheCreationTokens)
        self.cacheReadTokens = max(0, cacheReadTokens)
    }

    public static let zero = TokenUsage()

    /// 合併兩筆 token 統計。
    public static func + (lhs: TokenUsage, rhs: TokenUsage) -> TokenUsage {
        TokenUsage(
            inputTokens: lhs.inputTokens + rhs.inputTokens,
            outputTokens: lhs.outputTokens + rhs.outputTokens,
            cacheCreationTokens: lhs.cacheCreationTokens + rhs.cacheCreationTokens,
            cacheReadTokens: lhs.cacheReadTokens + rhs.cacheReadTokens
        )
    }
}

/// 用量狀態為 `unknown` 或 `unavailable` 時的結構化原因。
///
/// 原因以結構化枚舉保存，不預先固化成特定語言的字串；
/// 呈現層可依當下介面語言透過 `localizedText` 即時轉成對應文字，切換語言無須重新收集用量。
/// 不得包含對話內容、Prompt、密碼或 API Key。
public enum UsageStatusReason: Hashable, Sendable, Codable, ExpressibleByStringLiteral {
    case noDataReturned
    case claudeMissingQuota
    case claudeProjectsDirNotFound
    case claudeStatusLineNotEnabled
    case claudeStatusLineWaitingForData
    case claudeStatusLineInvalidSnapshot
    case claudeStatusLineStale
    case claudeStatusLineWindowReset
    case claudeStatusLineNoData
    case codexNoSessionLogs
    case codexNoTokenCountEvents
    case codexQuotaNotIntegrated
    case agyNotLoggedIn
    case agyAPIKeyModeUnsupported
    case agyExecutableNotFound
    case agyTimedOut
    case agyLaunchFailed
    case agyInvalidJSON
    case agyCommandStatusNotSuccess
    case agyNoQuotaData
    case agyTokensNotSupported
    case agyNonZeroExit(code: Int32)
    case custom(String)

    public init(stringLiteral value: String) {
        self = .custom(value)
    }

    /// 依目前介面語言轉為給使用者看的原因文字。
    public var localizedText: String {
        switch self {
        case .noDataReturned:
            L10n.text(.usageReasonNoDataReturned)
        case .claudeMissingQuota:
            L10n.text(.usageClaudeMissingQuota)
        case .claudeProjectsDirNotFound:
            L10n.text(.usageClaudeProjectsDirNotFound)
        case .claudeStatusLineNotEnabled:
            L10n.text(.usageClaudeStatusLineNotEnabled)
        case .claudeStatusLineWaitingForData:
            L10n.text(.usageClaudeStatusLineWaitingForData)
        case .claudeStatusLineInvalidSnapshot:
            L10n.text(.usageClaudeStatusLineInvalidSnapshot)
        case .claudeStatusLineStale:
            L10n.text(.usageClaudeStatusLineStale)
        case .claudeStatusLineWindowReset:
            L10n.text(.usageClaudeStatusLineWindowReset)
        case .claudeStatusLineNoData:
            L10n.text(.usageClaudeStatusLineNoData)
        case .codexNoSessionLogs:
            L10n.text(.usageCodexNoSessionLogs)
        case .codexNoTokenCountEvents:
            L10n.text(.usageCodexNoTokenCountEvents)
        case .codexQuotaNotIntegrated:
            L10n.text(.usageCodexQuotaNotIntegrated)
        case .agyNotLoggedIn:
            L10n.text(.usageAgyNotLoggedIn)
        case .agyAPIKeyModeUnsupported:
            L10n.text(.usageAgyAPIKeyModeUnsupported)
        case .agyExecutableNotFound:
            L10n.text(.usageAgyExecutableNotFound)
        case .agyTimedOut:
            L10n.text(.usageAgyTimedOut)
        case .agyLaunchFailed:
            L10n.text(.usageAgyLaunchFailed)
        case .agyInvalidJSON:
            L10n.text(.usageAgyInvalidJSON)
        case .agyCommandStatusNotSuccess:
            L10n.text(.usageAgyCommandStatusNotSuccess)
        case .agyNoQuotaData:
            L10n.text(.usageAgyNoQuotaData)
        case .agyTokensNotSupported:
            L10n.text(.usageAgyTokensNotSupported)
        case .agyNonZeroExit(let code):
            L10n.text(.usageAgyNonZeroExit, ["code": String(code)])
        case .custom(let text):
            text
        }
    }
}

/// 單一用量快照的狀態。
///
/// 訊號不足、未登入或無資料時為 `unknown` 或 `unavailable` 並附結構化原因，
/// 不以 0% 或舊數字代替。`reason` 不得包含對話內容、Prompt、密碼或 API Key。
public enum UsageStatus: Hashable, Sendable, Codable {
    /// 成功取得用量資料。
    case ok
    /// 來源存在或已查詢，但訊號不足、未登入或無本機快照，無法判定用量。
    case unknown(reason: UsageStatusReason)
    /// 來源無法使用（例如找不到 CLI、指令逾時、API Key 模式不支援配額查詢、發生非預期錯誤）。
    case unavailable(reason: UsageStatusReason)

    /// 是否為正常可用狀態。
    public var isOK: Bool {
        if case .ok = self { return true }
        return false
    }

    /// `unknown` 或 `unavailable` 時的結構化原因；`ok` 時為 nil。
    public var statusReason: UsageStatusReason? {
        switch self {
        case .ok: nil
        case .unknown(let reason), .unavailable(let reason): reason
        }
    }

    /// 依目前介面語言呈現的原因說明；`ok` 時為 nil。
    public var reason: String? {
        statusReason?.localizedText
    }
}

/// 單一來源（與可選模型群組）在某一時刻的純值用量快照。
///
/// 用量屬於帳號／模型群組層級，不是單一 Session／Pane 層級；
/// `sessionTokens` 僅作為選配欄位，供 Popover 在單一 Session 列附帶「該 Session 今日 token」。
/// 只含用量 metadata（百分比、reset 時間、token 數與狀態原因），不含任何對話內容、Prompt、密碼或 API Key。
public struct UsageSnapshot: Hashable, Sendable, Codable, Identifiable {
    /// 來源識別碼（Claude Code、agy、Codex）。
    public var provider: UsageProviderID
    /// 模型群組名稱；單一群組來源（例如 Claude Code）為 nil，多群組來源（例如 agy）為 `"Gemini"`、`"3P"` 等。
    public var modelGroup: String?
    /// 5 小時滾動窗口用量與重置時間；無資料時為 nil。
    public var fiveHour: QuotaWindow?
    /// 週窗口用量與重置時間；無資料時為 nil。
    public var weekly: QuotaWindow?
    /// 30 天窗口用量與重置時間（例如 Codex free 方案）；無資料時為 nil。
    public var monthly: QuotaWindow?
    /// 今日累計 token 數；不提供 token 統計的來源或無資料時為 nil。
    public var todayTokens: TokenUsage?
    /// 各 Session 的今日 token 小計（鍵為來源的 session ID）；沒有時為空字典。
    public var sessionTokens: [String: TokenUsage]
    /// 此快照最後確認／更新的時間（例如快取的 `fetchedAt` 或 CLI 查詢完成時間），供 Core 做過期判定。
    public var updatedAt: Date
    /// 額度百分比狀態（5 小時與週額度 % 是否成功取得）。
    public var quotaStatus: UsageStatus
    /// Token 統計狀態（今日與各 Session token 是否成功取得）。
    public var tokenStatus: UsageStatus

    /// 額度百分比或 token 統計任一項為 `.ok` 時為 true。
    public var hasAnyOKStatus: Bool {
        quotaStatus.isOK || tokenStatus.isOK
    }

    /// 穩定的快照識別碼，組合 `provider` 與 `modelGroup`。
    public var id: String {
        if let modelGroup, !modelGroup.isEmpty {
            return "\(provider.rawValue):\(modelGroup)"
        }
        return provider.rawValue
    }

    public init(
        provider: UsageProviderID,
        modelGroup: String? = nil,
        fiveHour: QuotaWindow? = nil,
        weekly: QuotaWindow? = nil,
        monthly: QuotaWindow? = nil,
        todayTokens: TokenUsage? = nil,
        sessionTokens: [String: TokenUsage] = [:],
        updatedAt: Date,
        quotaStatus: UsageStatus = .ok,
        tokenStatus: UsageStatus = .ok
    ) {
        self.provider = provider
        self.modelGroup = modelGroup?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == true
            ? nil
            : modelGroup
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.monthly = monthly
        self.todayTokens = todayTokens
        self.sessionTokens = sessionTokens
        self.updatedAt = updatedAt
        self.quotaStatus = quotaStatus
        self.tokenStatus = tokenStatus
    }

    /// 建立一筆額度與 token 皆為 `unknown` 狀態的快照（不帶任何百分比或 token 數字）。
    public static func unknown(
        provider: UsageProviderID,
        modelGroup: String? = nil,
        reason: UsageStatusReason,
        updatedAt: Date
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            modelGroup: modelGroup,
            fiveHour: nil,
            weekly: nil,
            todayTokens: nil,
            sessionTokens: [:],
            updatedAt: updatedAt,
            quotaStatus: .unknown(reason: reason),
            tokenStatus: .unknown(reason: reason)
        )
    }

    /// 建立一筆額度與 token 皆為 `unavailable` 狀態的快照（不帶任何百分比或 token 數字）。
    public static func unavailable(
        provider: UsageProviderID,
        modelGroup: String? = nil,
        reason: UsageStatusReason,
        updatedAt: Date
    ) -> UsageSnapshot {
        UsageSnapshot(
            provider: provider,
            modelGroup: modelGroup,
            fiveHour: nil,
            weekly: nil,
            todayTokens: nil,
            sessionTokens: [:],
            updatedAt: updatedAt,
            quotaStatus: .unavailable(reason: reason),
            tokenStatus: .unavailable(reason: reason)
        )
    }
}
