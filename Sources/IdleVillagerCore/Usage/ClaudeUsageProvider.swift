import Foundation

/// 讀取 Claude Code 本機紀錄檔（`~/.claude/projects/**/*.jsonl`）與 statusline 額度的 `UsageProvider`。
///
/// 實作邊界與隱私規範：
/// - 所有檔案系統列舉與位元組讀取皆透過注入的 `UsageFileSource` 完成，Core 不直接呼叫 `FileManager` 或 `FileHandle`。
/// - 僅以白名單解碼用量紀錄，絕不讀取或留存對話內容、Prompt、API Key、OAuth token 或鑰匙圈。
/// - 透過共用的 `IncrementalUsageFileCache` 以檔案修改時間過濾與位元組位移增量快取，避免每次輪詢全量重讀。
public actor ClaudeUsageProvider: UsageProvider {
    public nonisolated let providerID: UsageProviderID = .claude

    private let projectsDirectory: URL
    private let fileSource: any UsageFileSource
    private let quotaLoader: @Sendable (Date) -> ClaudeStatusLineQuotaResult
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    private var cache = IncrementalUsageFileCache<[ClaudeUsageRecord]>()

    /// 建立 Claude Code 用量讀取器。
    ///
    /// - Parameters:
    ///   - projectsDirectory: JSONL 紀錄根目錄（正式環境預設為 `~/.claude/projects`）。
    ///   - fileSource: 檔案列舉與位元組區段讀取介面。
    ///   - quotaLoader: 依當下時間載入 statusline 額度結果的閉包；預設回傳無額度資料的 `.unknown`。
    ///   - calendar: 判定「今日」邊界使用的日曆，預設為系統目前時區（`.current`）。
    ///   - now: 取得目前時間的閉包，供測試注入固定時間。
    public init(
        projectsDirectory: URL,
        fileSource: any UsageFileSource,
        quotaLoader: @escaping @Sendable (Date) -> ClaudeStatusLineQuotaResult = { _ in
            ClaudeStatusLineQuotaResult(
                quotaStatus: .unknown(reason: ClaudeUsageParser.missingQuotaReason)
            )
        },
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.projectsDirectory = projectsDirectory
        self.fileSource = fileSource
        self.quotaLoader = quotaLoader
        self.calendar = calendar
        self.now = now
    }

    public func fetchUsage() async throws -> [UsageSnapshot] {
        let currentTime = now()
        let dayStart = calendar.startOfDay(for: currentTime)
        cache.pruneIfDayChanged(dayStart: dayStart) { records, newDayStart in
            records.removeAll { $0.timestamp < newDayStart }
        }

        let quotaResult = quotaLoader(currentTime)

        // 預留 1 小時安全緩衝（涵蓋日光節約時間或微幅時鐘偏移），同時略過所有歷史舊檔。
        let mtimeCutoff = dayStart.addingTimeInterval(-3600)
        let filter = UsageFileFilter(pathExtension: "jsonl", modifiedSince: mtimeCutoff)
        guard let candidateFiles = fileSource.listFiles(in: projectsDirectory, matching: filter) else {
            cache.removeAll()
            return [
                UsageSnapshot(
                    provider: .claude,
                    modelGroup: nil,
                    fiveHour: quotaResult.fiveHour,
                    weekly: quotaResult.weekly,
                    todayTokens: nil,
                    sessionTokens: [:],
                    updatedAt: currentTime,
                    quotaStatus: quotaResult.quotaStatus,
                    tokenStatus: .unknown(reason: ClaudeUsageParser.projectsDirectoryNotFoundReason)
                ),
            ]
        }

        cache.sync(
            files: candidateFiles,
            fileSource: fileSource,
            makeInitialState: { _ in [] },
            applyChunk: { records, chunk, url in
                let parsed = ClaudeUsageParser.parse(
                    data: chunk,
                    fallbackSessionID: Self.fallbackSessionID(for: url)
                )
                records.append(contentsOf: parsed.records.filter { $0.timestamp >= dayStart })
            }
        )

        var allRecords: [ClaudeUsageRecord] = []
        for entryRecords in cache.mapSortedEntries({ _, complete, trailing in (complete, trailing) }) {
            allRecords.append(contentsOf: entryRecords.0)
            if let trailing = entryRecords.1 {
                allRecords.append(contentsOf: trailing)
            }
        }

        let summary = ClaudeUsageParser.aggregateToday(
            records: allRecords,
            now: currentTime,
            calendar: calendar
        )

        return [
            ClaudeUsageParser.makeSnapshot(
                from: summary,
                updatedAt: currentTime,
                quotaResult: quotaResult
            ),
        ]
    }

    private static func fallbackSessionID(for url: URL) -> String? {
        let parent = url.deletingLastPathComponent()
        if parent.lastPathComponent == "subagents" {
            let sessionDirName = parent.deletingLastPathComponent().lastPathComponent
            return sessionDirName.isEmpty ? nil : sessionDirName
        }
        let stem = url.deletingPathExtension().lastPathComponent
        return stem.isEmpty ? nil : stem
    }
}
