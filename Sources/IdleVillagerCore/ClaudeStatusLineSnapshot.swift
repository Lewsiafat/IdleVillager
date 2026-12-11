import Foundation

/// 從 Claude Code statusline 包裝腳本寫入的本機快照檔解析出的純值資料。
///
/// 嚴格遵守白名單原則：僅包含寫入時間（`updated_at`）以及 `five_hour`、`seven_day` 兩個視窗的
/// 已用百分比與重置時間；不包含對話內容、Prompt、憑證或 statusline stdin 的其他欄位。
public struct ClaudeStatusLineSnapshot: Hashable, Sendable {
    public var updatedAt: Date
    public var fiveHour: QuotaWindow?
    public var weekly: QuotaWindow?

    public init(
        updatedAt: Date,
        fiveHour: QuotaWindow? = nil,
        weekly: QuotaWindow? = nil
    ) {
        self.updatedAt = updatedAt
        self.fiveHour = fiveHour
        self.weekly = weekly
    }
}

/// 評估 Claude Code statusline 快照後的額度結果，供 `ClaudeUsageProvider` 填入 `UsageSnapshot`。
public struct ClaudeStatusLineQuotaResult: Hashable, Sendable {
    public var fiveHour: QuotaWindow?
    public var weekly: QuotaWindow?
    public var quotaStatus: UsageStatus

    public init(
        fiveHour: QuotaWindow? = nil,
        weekly: QuotaWindow? = nil,
        quotaStatus: UsageStatus
    ) {
        self.fiveHour = fiveHour
        self.weekly = weekly
        self.quotaStatus = quotaStatus
    }
}

/// Claude Code statusline 快照檔的白名單解析與有效／過期判定純函式集合。
public enum ClaudeStatusLineSnapshotParser {
    /// 預設快照過期門檻：30 分鐘（1800 秒）。
    ///
    /// Claude Code 僅在工作階段收到 API 回應時觸發 statusline；超過此時間未更新即標為過期且不顯示舊數字。
    public static let defaultStaleThreshold: TimeInterval = 1_800

    private struct RawSnapshot: Decodable {
        let updated_at: Double?
        let five_hour: RawWindow?
        let seven_day: RawWindow?
    }

    private struct RawWindow: Decodable {
        let used_percentage: Double?
        let resets_at: Double?
    }

    /// 以白名單解碼快照檔位元組資料。
    ///
    /// 僅解碼 `updated_at`、`five_hour` 與 `seven_day`；缺少有效 `updated_at` 或 JSON 損壞時回傳 nil。
    public static func parse(data: Data) -> ClaudeStatusLineSnapshot? {
        guard !data.isEmpty else { return nil }
        guard let raw = try? JSONDecoder().decode(RawSnapshot.self, from: data) else {
            return nil
        }
        guard let updatedAtSeconds = raw.updated_at, updatedAtSeconds.isFinite else {
            return nil
        }
        let updatedAt = Date(timeIntervalSince1970: updatedAtSeconds)
        let fiveHour = parseWindow(raw.five_hour)
        let weekly = parseWindow(raw.seven_day)
        return ClaudeStatusLineSnapshot(
            updatedAt: updatedAt,
            fiveHour: fiveHour,
            weekly: weekly
        )
    }

    /// 解析快照 JSON 字串（方便單元測試使用）。
    public static func parse(json: String) -> ClaudeStatusLineSnapshot? {
        parse(data: Data(json.utf8))
    }

    /// 依當下時間評估快照的有效性、重置視窗與過期狀態。
    ///
    /// 規則：
    /// - 超過 `staleThreshold` 未更新時，一律回傳 `.unknown` 且清空 `fiveHour`／`weekly`，絕不顯示舊數字。
    /// - 個別視窗若已過 `resetsAt`（`resetsAt <= now`），該視窗視為無資料（`nil`）。
    /// - 至少保留一個有效視窗時 `quotaStatus` 為 `.ok`；若全部視窗皆過期或無資料則為 `.unknown`。
    public static func evaluate(
        snapshot: ClaudeStatusLineSnapshot,
        now: Date,
        staleThreshold: TimeInterval = defaultStaleThreshold
    ) -> ClaudeStatusLineQuotaResult {
        if now.timeIntervalSince(snapshot.updatedAt) > staleThreshold {
            return ClaudeStatusLineQuotaResult(
                fiveHour: nil,
                weekly: nil,
                quotaStatus: .unknown(reason: L10n.text(.usageClaudeStatusLineStale))
            )
        }

        let hadAnyWindow = snapshot.fiveHour != nil || snapshot.weekly != nil
        let validFiveHour = snapshot.fiveHour.flatMap { $0.isResetPassed(at: now) ? nil : $0 }
        let validWeekly = snapshot.weekly.flatMap { $0.isResetPassed(at: now) ? nil : $0 }

        if validFiveHour != nil || validWeekly != nil {
            return ClaudeStatusLineQuotaResult(
                fiveHour: validFiveHour,
                weekly: validWeekly,
                quotaStatus: .ok
            )
        }

        let reason = hadAnyWindow
            ? L10n.text(.usageClaudeStatusLineWindowReset)
            : L10n.text(.usageClaudeStatusLineNoData)
        return ClaudeStatusLineQuotaResult(
            fiveHour: nil,
            weekly: nil,
            quotaStatus: .unknown(reason: reason)
        )
    }

    /// 從指定路徑讀取並評估 statusline 快照檔。
    ///
    /// - Parameters:
    ///   - paths: 支援目錄與 Claude 設定檔路徑（測試可注入暫存目錄）。
    ///   - now: 評估用的當下時間。
    ///   - staleThreshold: 快照過期門檻（秒）。
    public static func loadAndEvaluate(
        paths: ClaudeStatusLinePaths = .default,
        now: Date,
        staleThreshold: TimeInterval = defaultStaleThreshold
    ) -> ClaudeStatusLineQuotaResult {
        let snapshotURL = paths.snapshotURL
        guard FileManager.default.fileExists(atPath: snapshotURL.path) else {
            let status = ClaudeStatusLineManager.readStatusSync(paths: paths)
            let reason = status.isEnabled
                ? L10n.text(.usageClaudeStatusLineWaitingForData)
                : L10n.text(.usageClaudeStatusLineNotEnabled)
            return ClaudeStatusLineQuotaResult(
                fiveHour: nil,
                weekly: nil,
                quotaStatus: .unknown(reason: reason)
            )
        }

        guard let data = try? Data(contentsOf: snapshotURL),
              let snapshot = parse(data: data)
        else {
            return ClaudeStatusLineQuotaResult(
                fiveHour: nil,
                weekly: nil,
                quotaStatus: .unknown(reason: L10n.text(.usageClaudeStatusLineInvalidSnapshot))
            )
        }

        return evaluate(snapshot: snapshot, now: now, staleThreshold: staleThreshold)
    }

    private static func parseWindow(_ raw: RawWindow?) -> QuotaWindow? {
        guard let raw,
              let usedRaw = raw.used_percentage,
              let usedPercent = UsagePercent(used: usedRaw)
        else {
            return nil
        }
        let resetsAt: Date?
        if let resetsSeconds = raw.resets_at, resetsSeconds.isFinite {
            resetsAt = Date(timeIntervalSince1970: resetsSeconds)
        } else {
            resetsAt = nil
        }
        return QuotaWindow(usedPercent: usedPercent, resetsAt: resetsAt)
    }
}
