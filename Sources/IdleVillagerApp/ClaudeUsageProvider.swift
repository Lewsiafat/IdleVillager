import Foundation
import IdleVillagerCore

/// 讀取本機 `~/.claude/projects/**/*.jsonl` 與 statusline 快照檔的 `UsageProvider`。
///
/// 實作邊界與隱私規範：
/// - 僅讀取 `projectsDirectory` 下的 `.jsonl` 檔（白名單解碼 token）與 `statusLinePaths.snapshotURL`
///   （白名單解碼 `updated_at`、`five_hour`、`seven_day` 的已用百分比與重置時間）。
/// - 絕不讀取對話內容、Prompt、API Key、OAuth token、`~/.claude.json` 或鑰匙圈。
/// - 內建以檔案修改時間過濾與位元組位移增量快取，避免在大量歷史紀錄檔下每次全量重讀。
actor ClaudeUsageProvider: UsageProvider {
    nonisolated let providerID: UsageProviderID = .claude

    /// 預設的 Claude Code 專案紀錄目錄（`~/.claude/projects`）。
    static var defaultProjectsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    private struct CachedFile {
        var fileSize: UInt64
        var modificationDate: Date?
        /// 已解析完畢、以換行結尾的最後位元組位移。
        var byteOffset: UInt64
        /// 來自完整換行區段的今日用量紀錄。
        var completeRecords: [ClaudeUsageRecord]
        /// 來自尚未換行尾部的今日用量紀錄（下次增量讀取時會被重新解析並覆蓋）。
        var trailingRecords: [ClaudeUsageRecord]
    }

    private let projectsDirectory: URL
    private let statusLinePaths: ClaudeStatusLinePaths
    private let quotaStaleThreshold: TimeInterval
    private let calendar: Calendar
    private let now: @Sendable () -> Date

    private var cache: [URL: CachedFile] = [:]
    private var cachedDayStart: Date?

    /// 建立 Claude Code 本機用量讀取器。
    ///
    /// - Parameters:
    ///   - projectsDirectory: JSONL 紀錄根目錄，預設為 `~/.claude/projects`。
    ///   - statusLinePaths: statusline 包裝腳本與快照檔路徑，預設為 `~/Library/Application Support/IdleVillager/`。
    ///   - quotaStaleThreshold: statusline 快照過期門檻（秒），預設為 30 分鐘。
    ///   - calendar: 判定「今日」邊界使用的日曆，預設為系統目前時區（`.current`）。
    ///   - now: 取得目前時間的閉包，供測試注入固定時間。
    init(
        projectsDirectory: URL = ClaudeUsageProvider.defaultProjectsDirectory,
        statusLinePaths: ClaudeStatusLinePaths = .default,
        quotaStaleThreshold: TimeInterval = ClaudeStatusLineSnapshotParser.defaultStaleThreshold,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) {
        self.projectsDirectory = projectsDirectory
        self.statusLinePaths = statusLinePaths
        self.quotaStaleThreshold = quotaStaleThreshold
        self.calendar = calendar
        self.now = now
    }

    func fetchUsage() async throws -> [UsageSnapshot] {
        let currentTime = now()
        let dayStart = calendar.startOfDay(for: currentTime)
        pruneCacheIfDayChanged(newDayStart: dayStart)

        let quotaResult = ClaudeStatusLineSnapshotParser.loadAndEvaluate(
            paths: statusLinePaths,
            now: currentTime,
            staleThreshold: quotaStaleThreshold
        )

        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: projectsDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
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

        // 預留 1 小時安全緩衝（涵蓋日光節約時間或微幅時鐘偏移），同時略過所有歷史舊檔。
        let mtimeCutoff = dayStart.addingTimeInterval(-3600)
        let candidateFiles = discoverCandidateFiles(in: projectsDirectory, modifiedSince: mtimeCutoff)

        var seenURLs: Set<URL> = []
        seenURLs.reserveCapacity(candidateFiles.count)

        for candidate in candidateFiles {
            let url = candidate.url
            seenURLs.insert(url)
            updateCache(for: candidate, dayStart: dayStart)
        }

        // 清除已不存在或已不在今日視窗內的快取項目。
        for cachedURL in cache.keys where !seenURLs.contains(cachedURL) {
            cache.removeValue(forKey: cachedURL)
        }

        var allRecords: [ClaudeUsageRecord] = []
        for entry in cache.values {
            allRecords.append(contentsOf: entry.completeRecords)
            allRecords.append(contentsOf: entry.trailingRecords)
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

    private struct CandidateFile {
        let url: URL
        let fileSize: UInt64
        let modificationDate: Date?
    }

    private func discoverCandidateFiles(in root: URL, modifiedSince cutoff: Date) -> [CandidateFile] {
        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = FileManager.default.enumerator(
            at: root,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles]
        ) else {
            return []
        }

        var results: [CandidateFile] = []
        for case let fileURL as URL in enumerator {
            guard fileURL.pathExtension == "jsonl" else { continue }
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true
            else {
                continue
            }

            if let mtime = values.contentModificationDate, mtime < cutoff {
                continue
            }

            let fileSize = UInt64(max(0, values.fileSize ?? 0))
            results.append(
                CandidateFile(
                    url: fileURL.standardizedFileURL,
                    fileSize: fileSize,
                    modificationDate: values.contentModificationDate
                )
            )
        }
        return results
    }

    private func pruneCacheIfDayChanged(newDayStart: Date) {
        guard cachedDayStart != newDayStart else { return }
        cachedDayStart = newDayStart

        for (url, var entry) in cache {
            entry.completeRecords.removeAll { $0.timestamp < newDayStart }
            entry.trailingRecords.removeAll { $0.timestamp < newDayStart }
            cache[url] = entry
        }
    }

    private func updateCache(for candidate: CandidateFile, dayStart: Date) {
        let url = candidate.url
        let fallbackSessionID = Self.fallbackSessionID(for: url)

        if var existing = cache[url] {
            if existing.fileSize == candidate.fileSize,
               existing.modificationDate == candidate.modificationDate
            {
                return
            }

            if candidate.fileSize >= existing.fileSize, existing.byteOffset <= candidate.fileSize {
                guard let chunk = Self.readBytes(from: url, startingAt: existing.byteOffset) else {
                    return
                }
                let split = ClaudeUsageParser.splitAtLastNewline(chunk)
                if !split.complete.isEmpty {
                    let parsedComplete = ClaudeUsageParser.parse(
                        data: split.complete,
                        fallbackSessionID: fallbackSessionID
                    )
                    existing.completeRecords.append(
                        contentsOf: parsedComplete.records.filter { $0.timestamp >= dayStart }
                    )
                    existing.byteOffset += UInt64(split.completeByteCount)
                }

                if split.trailing.isEmpty {
                    existing.trailingRecords = []
                } else {
                    let parsedTrailing = ClaudeUsageParser.parse(
                        data: split.trailing,
                        fallbackSessionID: fallbackSessionID
                    )
                    existing.trailingRecords = parsedTrailing.records.filter { $0.timestamp >= dayStart }
                }

                existing.fileSize = candidate.fileSize
                existing.modificationDate = candidate.modificationDate
                cache[url] = existing
                return
            }
        }

        // 新檔案或檔案被截斷／重寫：從頭讀取並建立快取。
        guard let data = Self.readBytes(from: url, startingAt: 0) else {
            cache.removeValue(forKey: url)
            return
        }

        let split = ClaudeUsageParser.splitAtLastNewline(data)
        let completeRecords: [ClaudeUsageRecord]
        if split.complete.isEmpty {
            completeRecords = []
        } else {
            completeRecords = ClaudeUsageParser.parse(
                data: split.complete,
                fallbackSessionID: fallbackSessionID
            ).records.filter { $0.timestamp >= dayStart }
        }

        let trailingRecords: [ClaudeUsageRecord]
        if split.trailing.isEmpty {
            trailingRecords = []
        } else {
            trailingRecords = ClaudeUsageParser.parse(
                data: split.trailing,
                fallbackSessionID: fallbackSessionID
            ).records.filter { $0.timestamp >= dayStart }
        }

        cache[url] = CachedFile(
            fileSize: candidate.fileSize,
            modificationDate: candidate.modificationDate,
            byteOffset: UInt64(split.completeByteCount),
            completeRecords: completeRecords,
            trailingRecords: trailingRecords
        )
    }

    private static func readBytes(from url: URL, startingAt offset: UInt64) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? handle.close() }

        do {
            if offset > 0 {
                try handle.seek(toOffset: offset)
            }
            return try handle.readToEnd() ?? Data()
        } catch {
            return nil
        }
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
