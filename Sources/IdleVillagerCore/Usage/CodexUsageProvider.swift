import Foundation

/// 讀取本機 Codex rollout 紀錄檔（`~/.codex/sessions/**/rollout-*.jsonl`）的 `UsageProvider`。
///
/// 實作邊界與隱私規範：
/// - 所有檔案系統列舉與位元組讀取皆透過注入的 `UsageFileSource` 完成，Core 不直接呼叫 `FileManager` 或 `FileHandle`。
/// - 僅讀取符合 `rollout-*.jsonl` 命名規則的一般檔案，絕不存取 `~/.codex/auth.json`、憑證或其他 Codex 檔案。
/// - 透過共用的 `IncrementalUsageFileCache` 以位元組位移增量讀取，快取內僅保存白名單解析後的數值事件與額度視窗，不留存原始 JSONL 位元組或對話內容。
public actor CodexUsageProvider: UsageProvider {
    public nonisolated let providerID: UsageProviderID = .codex

    private let sessionsDirectory: URL
    private let fileSource: any UsageFileSource
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    private var cache = IncrementalUsageFileCache<CodexRolloutAccumulator>()

    /// 建立 Codex 本機 rollout 用量讀取器。
    ///
    /// - Parameters:
    ///   - sessionsDirectory: rollout 紀錄根目錄（正式環境預設為 `~/.codex/sessions`）。
    ///   - fileSource: 檔案列舉與位元組區段讀取介面。
    ///   - calendar: 判定「今日」邊界使用的日曆，預設為系統目前時區（`.current`）。
    ///   - now: 取得目前時間的閉包，供測試注入固定時間。
    public init(
        sessionsDirectory: URL,
        fileSource: any UsageFileSource,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.sessionsDirectory = sessionsDirectory
        self.fileSource = fileSource
        self.calendar = calendar
        self.now = now
    }

    public func fetchUsage() async throws -> [UsageSnapshot] {
        let evaluationTime = now()
        let dayStart = calendar.startOfDay(for: evaluationTime)
        cache.pruneIfDayChanged(dayStart: dayStart) { accumulator, newDayStart in
            accumulator.pruneBefore(dayStart: newDayStart)
        }

        let filter = UsageFileFilter(filenamePrefix: "rollout-", pathExtension: "jsonl")
        guard let rolloutFiles = fileSource.listFiles(in: sessionsDirectory, matching: filter),
              !rolloutFiles.isEmpty
        else {
            cache.removeAll()
            return [
                CodexRolloutUsageParser.buildSnapshot(
                    from: [],
                    hasRolloutFiles: false,
                    updatedAt: evaluationTime
                ),
            ]
        }

        cache.sync(
            files: rolloutFiles,
            fileSource: fileSource,
            makeInitialState: { _ in CodexRolloutAccumulator() },
            applyChunk: { accumulator, chunk, _ in
                accumulator.append(data: chunk)
            }
        )

        let parsedSessions = cache.mapSortedEntries { url, complete, trailing in
            let fallbackID = CodexRolloutUsageParser.fallbackSessionID(
                fromFilename: url.lastPathComponent
            )
            return complete.merged(with: trailing).buildSessionUsage(
                fallbackSessionID: fallbackID,
                now: evaluationTime,
                calendar: calendar
            )
        }

        return [
            CodexRolloutUsageParser.buildSnapshot(
                from: parsedSessions,
                hasRolloutFiles: true,
                updatedAt: evaluationTime
            ),
        ]
    }
}
