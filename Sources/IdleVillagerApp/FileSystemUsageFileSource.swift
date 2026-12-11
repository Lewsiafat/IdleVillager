import Foundation
import IdleVillagerCore

/// App 層的本機檔案系統 `UsageFileSource` adapter。
///
/// 封裝 `FileManager` 目錄列舉與 `FileHandle` 位元組區段讀取，讓 Core 內的用量 Provider
/// 與增量快取不直接接觸檔案系統 API。
struct FileSystemUsageFileSource: UsageFileSource {
    func listFiles(in directory: URL, matching filter: UsageFileFilter) -> [UsageFileEntry]? {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return nil
        }

        let keys: [URLResourceKey] = [.isRegularFileKey, .contentModificationDateKey, .fileSizeKey]
        guard let enumerator = fileManager.enumerator(
            at: directory,
            includingPropertiesForKeys: keys,
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var results: [UsageFileEntry] = []
        for case let fileURL as URL in enumerator {
            guard let values = try? fileURL.resourceValues(forKeys: Set(keys)),
                  values.isRegularFile == true
            else {
                continue
            }

            let modificationDate = values.contentModificationDate
            guard filter.matches(url: fileURL, modificationDate: modificationDate) else {
                continue
            }

            let fileSize = UInt64(max(0, values.fileSize ?? 0))
            results.append(
                UsageFileEntry(
                    url: fileURL.standardizedFileURL,
                    fileSize: fileSize,
                    modificationDate: modificationDate
                )
            )
        }
        return results.sorted { $0.url.path < $1.url.path }
    }

    func readBytes(from url: URL, startingAt offset: UInt64) -> Data? {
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
}

extension ClaudeUsageProvider {
    /// 預設的 Claude Code 專案紀錄目錄（`~/.claude/projects`）。
    static var defaultProjectsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".claude/projects", isDirectory: true)
    }

    /// 建立以本機檔案系統與 statusline 快照為資料來源的正式環境 `ClaudeUsageProvider`。
    static func live(
        projectsDirectory: URL = defaultProjectsDirectory,
        statusLinePaths: ClaudeStatusLinePaths = .default,
        quotaStaleThreshold: TimeInterval = ClaudeStatusLineSnapshotParser.defaultStaleThreshold,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> ClaudeUsageProvider {
        ClaudeUsageProvider(
            projectsDirectory: projectsDirectory,
            fileSource: FileSystemUsageFileSource(),
            quotaLoader: { currentTime in
                ClaudeStatusLineSnapshotParser.loadAndEvaluate(
                    paths: statusLinePaths,
                    now: currentTime,
                    staleThreshold: quotaStaleThreshold
                )
            },
            calendar: calendar,
            now: now
        )
    }
}

extension CodexUsageProvider {
    /// 預設的 Codex rollout 紀錄目錄（`~/.codex/sessions`）。
    static var defaultSessionsDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true)
    }

    /// 建立以本機檔案系統為資料來源的正式環境 `CodexUsageProvider`。
    static func live(
        sessionsDirectory: URL = defaultSessionsDirectory,
        calendar: Calendar = .current,
        now: @escaping @Sendable () -> Date = Date.init
    ) -> CodexUsageProvider {
        CodexUsageProvider(
            sessionsDirectory: sessionsDirectory,
            fileSource: FileSystemUsageFileSource(),
            calendar: calendar,
            now: now
        )
    }
}
