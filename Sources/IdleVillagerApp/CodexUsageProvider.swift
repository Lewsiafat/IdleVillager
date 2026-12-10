import Foundation
import IdleVillagerCore

/// Reads local Codex rollout logs (`~/.codex/sessions/**/rollout-*.jsonl`) and delegates
/// `token_count` parsing and today-token aggregation to `CodexRolloutUsageParser`.
///
/// Privacy boundary:
/// - Only reads regular files named `rollout-*.jsonl` inside the sessions directory.
/// - Never accesses `~/.codex/auth.json`, credentials, or other Codex files.
/// - Never logs raw JSONL lines or conversation content.
/// - 5h/weekly quota windows remain `nil` with an `.unknown` reason until #75 is implemented.
struct CodexUsageProvider: UsageProvider {
    nonisolated let providerID: UsageProviderID = .codex

    private let sessionsDirectoryURL: URL
    private let now: @Sendable () -> Date
    private let calendar: Calendar

    init(
        sessionsDirectoryURL: URL = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".codex", isDirectory: true)
            .appendingPathComponent("sessions", isDirectory: true),
        now: @escaping @Sendable () -> Date = { Date() },
        calendar: Calendar = .current
    ) {
        self.sessionsDirectoryURL = sessionsDirectoryURL
        self.now = now
        self.calendar = calendar
    }

    func fetchUsage() async throws -> [UsageSnapshot] {
        let evaluationTime = now()
        let rolloutURLs = discoverRolloutFiles(in: sessionsDirectoryURL)

        guard !rolloutURLs.isEmpty else {
            return [
                CodexRolloutUsageParser.buildSnapshot(
                    from: [],
                    hasRolloutFiles: false,
                    updatedAt: evaluationTime
                ),
            ]
        }

        var parsedSessions: [CodexRolloutSessionUsage] = []
        parsedSessions.reserveCapacity(rolloutURLs.count)

        for fileURL in rolloutURLs {
            // Skip unreadable files (e.g. concurrently rotated) without logging file contents.
            guard let data = try? Data(contentsOf: fileURL) else { continue }
            let fallbackID = CodexRolloutUsageParser.fallbackSessionID(
                fromFilename: fileURL.lastPathComponent
            )
            let sessionUsage = CodexRolloutUsageParser.parseRolloutFile(
                data: data,
                fallbackSessionID: fallbackID,
                now: evaluationTime,
                calendar: calendar
            )
            parsedSessions.append(sessionUsage)
        }

        return [
            CodexRolloutUsageParser.buildSnapshot(
                from: parsedSessions,
                hasRolloutFiles: true,
                updatedAt: evaluationTime
            ),
        ]
    }

    private func discoverRolloutFiles(in rootURL: URL) -> [URL] {
        let fileManager = FileManager.default
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: rootURL.path, isDirectory: &isDirectory),
              isDirectory.boolValue
        else {
            return []
        }

        guard let enumerator = fileManager.enumerator(
            at: rootURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles, .skipsPackageDescendants]
        ) else {
            return []
        }

        var matched: [URL] = []
        for case let fileURL as URL in enumerator {
            let name = fileURL.lastPathComponent
            guard name.hasPrefix("rollout-"), name.hasSuffix(".jsonl") else { continue }
            let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true else { continue }
            matched.append(fileURL)
        }
        return matched.sorted { $0.path < $1.path }
    }
}
