import Foundation

/// 用量顯示共用的純函式格式化工具，不依賴 SwiftUI 或 AppKit，便於 Core 單元測試。
public enum UsageFormatting {
    private static let englishShortMonths = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    /// 來源的固定顯示名稱（品牌名稱不隨介面語言改變）。
    public static func providerDisplayName(_ provider: UsageProviderID) -> String {
        switch provider {
        case .claude: "Claude Code"
        case .agy: "agy"
        case .codex: "Codex"
        }
    }

    /// 將已知的模型群組識別名稱轉為目前介面語言的顯示文字。
    public static func localizedModelGroup(_ modelGroup: String) -> String {
        switch modelGroup {
        case AgyModelGroup.gemini:
            L10n.text(.usageModelGroupGemini)
        case AgyModelGroup.claudeGPT:
            L10n.text(.usageModelGroupClaudeGPT)
        default:
            modelGroup
        }
    }

    /// 單一用量列的標題：單群組為來源名稱，多群組附上模型群組名稱（例如 `agy · Gemini`）。
    public static func rowTitle(provider: UsageProviderID, modelGroup: String?) -> String {
        let base = providerDisplayName(provider)
        if let modelGroup, !modelGroup.isEmpty {
            return "\(base) · \(localizedModelGroup(modelGroup))"
        }
        return base
    }

    /// 精簡重置倒數文字（例如 `1h26m`、`45m`、`<1m`、`2d5h`），供 Popover 列顯示。
    public static func compactCountdown(_ interval: TimeInterval) -> String {
        let clamped = max(0, interval)
        if clamped < 60 {
            return "<1m"
        }
        let totalMinutes = Int(clamped) / 60
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            return hours > 0 ? "\(days)d\(hours)h" : "\(days)d"
        }
        if hours > 0 {
            return minutes > 0 ? "\(hours)h\(minutes)m" : "\(hours)h"
        }
        return "\(minutes)m"
    }

    /// 口語化的重置倒數文字（例如「1 小時 26 分鐘」或「1 hour 26 minutes」），供無障礙文字使用。
    public static func spokenCountdown(_ interval: TimeInterval) -> String {
        let clamped = max(0, interval)
        if clamped < 60 {
            return L10n.text(.usageDurationLessThanMinute)
        }
        let totalMinutes = Int(clamped) / 60
        let days = totalMinutes / 1_440
        let hours = (totalMinutes % 1_440) / 60
        let minutes = totalMinutes % 60

        if days > 0 {
            let daysText = L10n.countText(one: .usageDurationDaysOne, other: .usageDurationDaysOther, count: days)
            guard hours > 0 else { return daysText }
            let hoursText = L10n.countText(one: .usageDurationHoursOne, other: .usageDurationHoursOther, count: hours)
            return L10n.text(.usageDurationDaysHours, ["days": daysText, "hours": hoursText])
        }
        if hours > 0 {
            let hoursText = L10n.countText(one: .usageDurationHoursOne, other: .usageDurationHoursOther, count: hours)
            guard minutes > 0 else { return hoursText }
            let minutesText = L10n.countText(one: .usageDurationMinutesOne, other: .usageDurationMinutesOther, count: minutes)
            return L10n.text(.usageDurationHoursMinutes, ["hours": hoursText, "minutes": minutesText])
        }
        return L10n.countText(one: .usageDurationMinutesOne, other: .usageDurationMinutesOther, count: minutes)
    }

    /// 週重置日期的簡短顯示文字（英文 `Dec 14`、繁體中文 `12/14`）。
    public static func resetDateText(
        _ date: Date,
        language: AppLanguage = L10n.current.language,
        timeZone: TimeZone = .current
    ) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let components = calendar.dateComponents([.month, .day], from: date)
        let month = components.month ?? 1
        let day = components.day ?? 1

        switch language {
        case .traditionalChinese:
            return "\(month)/\(day)"
        case .english:
            let index = min(max(month - 1, 0), englishShortMonths.count - 1)
            return "\(englishShortMonths[index]) \(day)"
        }
    }

    /// 將 token 數量格式化為精簡易讀字串（例如 `850`、`124.5K`、`1.25M`）。
    public static func tokenCount(_ count: Int) -> String {
        let safe = max(0, count)
        if safe < 1_000 {
            return "\(safe)"
        }
        if safe < 1_000_000 {
            let value = Double(safe) / 1_000.0
            let formatted = String(format: "%.1f", value)
            let trimmed = formatted.hasSuffix(".0") ? String(formatted.dropLast(2)) : formatted
            return "\(trimmed)K"
        }
        let value = Double(safe) / 1_000_000.0
        var formatted = String(format: "%.2f", value)
        while formatted.contains(".") && (formatted.hasSuffix("0") || formatted.hasSuffix(".")) {
            formatted.removeLast()
        }
        return "\(formatted)M"
    }

    /// 最後成功更新時間的人類可讀相對時間文字（規則與 `SessionListModel.Footer.lastUpdatedText(now:)` 一致）。
    public static func lastUpdatedText(lastUpdatedAt: Date?, now: Date) -> String {
        guard let lastUpdatedAt else { return L10n.text(.footerNeverUpdated) }
        let elapsed = Int(now.timeIntervalSince(lastUpdatedAt))
        let relative: String
        switch elapsed {
        case ..<10:
            relative = L10n.text(.timeJustNow)
        case ..<60:
            relative = L10n.countText(one: .timeSecondsAgoOne, other: .timeSecondsAgoOther, count: elapsed)
        case ..<3_600:
            relative = L10n.countText(one: .timeMinutesAgoOne, other: .timeMinutesAgoOther, count: elapsed / 60)
        case ..<86_400:
            relative = L10n.countText(one: .timeHoursAgoOne, other: .timeHoursAgoOther, count: elapsed / 3_600)
        default:
            relative = L10n.countText(one: .timeDaysAgoOne, other: .timeDaysAgoOther, count: elapsed / 86_400)
        }
        return L10n.text(.footerLastUpdated, ["time": relative])
    }
}

/// Popover 獨立用量區的純值展示模型，由 `UsageAggregateSnapshot` 推導。
///
/// 畫面層只渲染此模型，不自行推論百分比、重置倒數或過期狀態。
public struct UsageSectionModel: Hashable, Sendable {
    /// 用量區中的單一列（對應一個來源或模型群組）。
    public struct Row: Hashable, Sendable, Identifiable {
        public enum StatusKind: Hashable, Sendable {
            case ok
            case unknown
            case unavailable
        }

        public var id: String
        public var provider: UsageProviderID
        public var title: String
        public var statusKind: StatusKind
        public var isStale: Bool
        /// 主要摘要文字：`.ok` 為百分比（含過期後綴）；`.unknown`/`.unavailable` 為「用量未知」加原因。
        public var primaryText: String
        /// 重置時間摘要（例如 `5h reset 1h26m · wk reset Dec 14`）；無重置資訊或非 `.ok` 時為 nil。
        public var resetText: String?
        /// 今日 token 小字（例如 `Today: 124.5K tokens`）；無 token 資訊或非 `.ok` 時為 nil。
        public var todayTokensText: String?
        /// 完整無障礙文字。
        public var accessibilityText: String

        public init(
            id: String,
            provider: UsageProviderID,
            title: String,
            statusKind: StatusKind,
            isStale: Bool,
            primaryText: String,
            resetText: String?,
            todayTokensText: String?,
            accessibilityText: String
        ) {
            self.id = id
            self.provider = provider
            self.title = title
            self.statusKind = statusKind
            self.isStale = isStale
            self.primaryText = primaryText
            self.resetText = resetText
            self.todayTokensText = todayTokensText
            self.accessibilityText = accessibilityText
        }

        init(entry: UsageEntry, now: Date, timeZone: TimeZone) {
            let snapshot = entry.snapshot
            let title = UsageFormatting.rowTitle(provider: snapshot.provider, modelGroup: snapshot.modelGroup)
            let staleSuffix = entry.isStale ? SessionListModel.staleSuffix : ""

            let statusKind: StatusKind
            let primaryText: String
            var resetText: String?
            var todayTokensText: String?

            if snapshot.tokenStatus.isOK, let tokens = snapshot.todayTokens {
                todayTokensText = L10n.text(.usageTodayTokens, [
                    "tokens": UsageFormatting.tokenCount(tokens.totalTokens),
                ])
            }
            let hasTodayTokens = todayTokensText != nil

            switch snapshot.quotaStatus {
            case .ok:
                statusKind = .ok
                var quotaParts: [String] = []
                if let fiveHour = snapshot.fiveHour {
                    quotaParts.append(L10n.text(.usageWindowFiveHour, ["percent": String(fiveHour.usedPercent.rounded)]))
                }
                if let weekly = snapshot.weekly {
                    quotaParts.append(L10n.text(.usageWindowWeekly, ["percent": String(weekly.usedPercent.rounded)]))
                }
                if quotaParts.isEmpty {
                    primaryText = L10n.text(.usageQuotaUnknown) + staleSuffix
                } else {
                    primaryText = quotaParts.joined(separator: " · ") + staleSuffix
                }

                var resetParts: [String] = []
                if let fiveHour = snapshot.fiveHour, let remaining = fiveHour.timeUntilReset(at: now) {
                    if fiveHour.isResetPassed(at: now) {
                        resetParts.append(L10n.text(.usageResetFiveHourSoon))
                    } else {
                        resetParts.append(L10n.text(.usageResetFiveHour, [
                            "countdown": UsageFormatting.compactCountdown(remaining),
                        ]))
                    }
                }
                if let weekly = snapshot.weekly, let resetsAt = weekly.resetsAt {
                    if weekly.isResetPassed(at: now) {
                        resetParts.append(L10n.text(.usageResetWeeklySoon))
                    } else {
                        resetParts.append(L10n.text(.usageResetWeekly, [
                            "date": UsageFormatting.resetDateText(resetsAt, timeZone: timeZone),
                        ]))
                    }
                }
                if !resetParts.isEmpty {
                    resetText = resetParts.joined(separator: " · ")
                }

            case .unknown(let reason):
                statusKind = .unknown
                let baseText = hasTodayTokens
                    ? Self.quotaUnknownText(reason: reason)
                    : Self.unknownText(reason: reason)
                primaryText = baseText + staleSuffix

            case .unavailable(let reason):
                statusKind = .unavailable
                let baseText = hasTodayTokens
                    ? Self.quotaUnknownText(reason: reason)
                    : Self.unknownText(reason: reason)
                primaryText = baseText + staleSuffix
            }

            var accessibilityParts = [title, primaryText]
            if let resetText { accessibilityParts.append(resetText) }
            if let todayTokensText { accessibilityParts.append(todayTokensText) }

            self.init(
                id: entry.id,
                provider: snapshot.provider,
                title: title,
                statusKind: statusKind,
                isStale: entry.isStale,
                primaryText: primaryText,
                resetText: resetText,
                todayTokensText: todayTokensText,
                accessibilityText: accessibilityParts.joined(separator: L10n.text(.clauseSeparator))
            )
        }

        private static func unknownText(reason: String) -> String {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return L10n.text(.usageUnknown)
            }
            return L10n.text(.usageUnknownWithReason, ["reason": trimmed])
        }

        private static func quotaUnknownText(reason: String) -> String {
            let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty {
                return L10n.text(.usageQuotaUnknown)
            }
            return L10n.text(.usageQuotaUnknownWithReason, ["reason": trimmed])
        }
    }

    public var title: String
    /// 用量區是否顯示（用量總開關關閉時為 false）。
    public var isVisible: Bool
    public var rows: [Row]
    /// 沒有任何列可顯示時的單行說明；有列或區段隱藏時為 nil。
    public var emptyStateText: String?
    public var lastUpdatedAt: Date?
    public var allStale: Bool

    public func lastUpdatedText(now: Date) -> String {
        UsageFormatting.lastUpdatedText(lastUpdatedAt: lastUpdatedAt, now: now)
    }

    public init(
        snapshot: UsageAggregateSnapshot,
        isEnabled: Bool = true,
        hasEnabledProviders: Bool = true,
        now: Date? = nil,
        timeZone: TimeZone = .current
    ) {
        let referenceTime = now ?? snapshot.evaluatedAt
        self.title = L10n.text(.usageSectionTitle)
        self.isVisible = isEnabled
        self.lastUpdatedAt = snapshot.lastUpdatedAt
        self.allStale = snapshot.allStale

        guard isEnabled else {
            self.rows = []
            self.emptyStateText = nil
            return
        }

        if !hasEnabledProviders {
            self.rows = []
            self.emptyStateText = L10n.text(.usageEmptyAllDisabled)
            return
        }

        let builtRows = snapshot.entries.map { Row(entry: $0, now: referenceTime, timeZone: timeZone) }
        self.rows = builtRows
        self.emptyStateText = builtRows.isEmpty ? L10n.text(.usageEmptyNoData) : nil
    }
}

extension UsageSectionModel {
    /// 依使用者設定建立 Popover 用量區模型。設定值由呼叫端傳入，模型本身不讀取偏好儲存。
    @MainActor
    public init(
        snapshot: UsageAggregateSnapshot,
        settings: AppSettings,
        now: Date? = nil,
        timeZone: TimeZone = .current
    ) {
        self.init(
            snapshot: snapshot,
            isEnabled: settings.usageEnabled,
            hasEnabledProviders: !settings.enabledUsageProviders.isEmpty,
            now: now,
            timeZone: timeZone
        )
    }
}
