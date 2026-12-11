import Foundation
import Testing
@testable import IdleVillagerCore

private func makeTempDir(_ name: String = "ClaudeStatusLineTests") throws -> URL {
    let dir = FileManager.default.temporaryDirectory
        .appendingPathComponent("\(name)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func makeTempPaths(in root: URL) -> ClaudeStatusLinePaths {
    // 刻意在支援目錄名稱中加入空白，模擬真實路徑 ~/Library/Application Support/IdleVillager。
    let supportDir = root.appendingPathComponent("Application Support/IdleVillager", isDirectory: true)
    let settingsURL = root.appendingPathComponent(".claude/settings.json", isDirectory: false)
    return ClaudeStatusLinePaths(supportDirectory: supportDir, claudeSettingsURL: settingsURL)
}

private struct ProcessOutput {
    let exitCode: Int32
    let stdout: String
    let stderr: String
}

private func runShellCommand(
    _ command: String,
    stdin: String,
    environment: [String: String]? = nil
) throws -> ProcessOutput {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/sh")
    process.arguments = ["-c", command]
    if let environment {
        var env = ProcessInfo.processInfo.environment
        for (k, v) in environment {
            env[k] = v
        }
        process.environment = env
    }

    let stdinPipe = Pipe()
    let stdoutPipe = Pipe()
    let stderrPipe = Pipe()
    process.standardInput = stdinPipe
    process.standardOutput = stdoutPipe
    process.standardError = stderrPipe

    try process.run()
    stdinPipe.fileHandleForWriting.write(Data(stdin.utf8))
    try stdinPipe.fileHandleForWriting.close()
    process.waitUntilExit()

    let stdoutData = stdoutPipe.fileHandleForReading.readDataToEndOfFile()
    let stderrData = stderrPipe.fileHandleForReading.readDataToEndOfFile()
    return ProcessOutput(
        exitCode: process.terminationStatus,
        stdout: String(decoding: stdoutData, as: UTF8.self),
        stderr: String(decoding: stderrData, as: UTF8.self)
    )
}

@Suite("ClaudeStatusLineSnapshotParser")
struct ClaudeStatusLineSnapshotParserTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func parsesBothWindowsAndIgnoresUnknownFields() throws {
        let json = """
        {
          "updated_at": 1799999900,
          "five_hour": { "used_percentage": 42.5, "resets_at": 1800010000 },
          "seven_day": { "used_percentage": 18, "resets_at": 1800500000 },
          "unexpected_secret": "do-not-read"
        }
        """
        let snapshot = try #require(ClaudeStatusLineSnapshotParser.parse(json: json))
        #expect(snapshot.updatedAt == Date(timeIntervalSince1970: 1_799_999_900))
        #expect(snapshot.fiveHour?.usedPercent.used == 42.5)
        #expect(snapshot.fiveHour?.resetsAt == Date(timeIntervalSince1970: 1_800_010_000))
        #expect(snapshot.weekly?.usedPercent.used == 18)
        #expect(snapshot.weekly?.resetsAt == Date(timeIntervalSince1970: 1_800_500_000))

        let evaluated = ClaudeStatusLineSnapshotParser.evaluate(snapshot: snapshot, now: Self.now)
        #expect(evaluated.quotaStatus == .ok)
        #expect(evaluated.fiveHour == snapshot.fiveHour)
        #expect(evaluated.weekly == snapshot.weekly)
    }

    @Test func dropsExpiredWindowWhileKeepingValidWindow() throws {
        let json = """
        {
          "updated_at": 1799999950,
          "five_hour": { "used_percentage": 80, "resets_at": 1799999999 },
          "seven_day": { "used_percentage": 25, "resets_at": 1800500000 }
        }
        """
        let snapshot = try #require(ClaudeStatusLineSnapshotParser.parse(json: json))
        let result = ClaudeStatusLineSnapshotParser.evaluate(snapshot: snapshot, now: Self.now)
        #expect(result.quotaStatus == .ok)
        #expect(result.fiveHour == nil)
        #expect(result.weekly?.usedPercent.used == 25)
    }

    @Test func returnsUnknownWhenAllWindowsPassedResetsAt() throws {
        let json = """
        {
          "updated_at": 1799999950,
          "five_hour": { "used_percentage": 80, "resets_at": 1800000000 },
          "seven_day": { "used_percentage": 25, "resets_at": 1799999000 }
        }
        """
        let snapshot = try #require(ClaudeStatusLineSnapshotParser.parse(json: json))
        let result = ClaudeStatusLineSnapshotParser.evaluate(snapshot: snapshot, now: Self.now)
        #expect(result.fiveHour == nil)
        #expect(result.weekly == nil)
        #expect(result.quotaStatus == .unknown(reason: L10n.text(.usageClaudeStatusLineWindowReset)))
    }

    @Test func staleSnapshotClearsOldNumbersAndMarksUnknown() throws {
        let json = """
        {
          "updated_at": 1799998000,
          "five_hour": { "used_percentage": 75, "resets_at": 1800010000 },
          "seven_day": { "used_percentage": 50, "resets_at": 1800500000 }
        }
        """
        let snapshot = try #require(ClaudeStatusLineSnapshotParser.parse(json: json))
        let result = ClaudeStatusLineSnapshotParser.evaluate(
            snapshot: snapshot,
            now: Self.now,
            staleThreshold: 1_800
        )
        #expect(result.fiveHour == nil)
        #expect(result.weekly == nil)
        #expect(result.quotaStatus == .unknown(reason: L10n.text(.usageClaudeStatusLineStale)))
    }

    @Test func missingSnapshotHintsToEnableInSettingsWhenNotEnabled() throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)

        let result = ClaudeStatusLineSnapshotParser.loadAndEvaluate(paths: paths, now: Self.now)
        #expect(result.fiveHour == nil)
        #expect(result.weekly == nil)
        #expect(result.quotaStatus == .unknown(reason: L10n.text(.usageClaudeStatusLineNotEnabled)))
    }

    @Test func missingSnapshotWaitsForResponseWhenEnabled() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = ClaudeStatusLineManager(paths: paths)
        try await manager.enable(now: Self.now)

        let result = ClaudeStatusLineSnapshotParser.loadAndEvaluate(paths: paths, now: Self.now)
        #expect(result.fiveHour == nil)
        #expect(result.weekly == nil)
        #expect(result.quotaStatus == .unknown(reason: L10n.text(.usageClaudeStatusLineWaitingForData)))
    }

    @Test func makeSnapshotIntegratesQuotaResultWithTodayTokens() {
        let summary = ClaudeDailyUsageSummary(
            todayTokens: TokenUsage(inputTokens: 1_000, outputTokens: 500),
            sessionTokens: ["s1": TokenUsage(inputTokens: 1_000, outputTokens: 500)],
            recordCount: 1
        )
        let fiveHour = QuotaWindow(usedPercent: UsagePercent(used: 33)!, resetsAt: Self.now.addingTimeInterval(3600))
        let quotaResult = ClaudeStatusLineQuotaResult(fiveHour: fiveHour, weekly: nil, quotaStatus: .ok)

        let snapshot = ClaudeUsageParser.makeSnapshot(
            from: summary,
            updatedAt: Self.now,
            quotaResult: quotaResult
        )
        #expect(snapshot.fiveHour == fiveHour)
        #expect(snapshot.weekly == nil)
        #expect(snapshot.quotaStatus == .ok)
        #expect(snapshot.tokenStatus == .ok)
        #expect(snapshot.todayTokens?.totalTokens == 1_500)
    }
}

@Suite("ClaudeStatusLineTransform")
struct ClaudeStatusLineTransformTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    private static let virtualPaths = ClaudeStatusLinePaths(
        supportDirectory: URL(fileURLWithPath: "/virtual/Application Support/IdleVillager", isDirectory: true),
        claudeSettingsURL: URL(fileURLWithPath: "/virtual/.claude/settings.json", isDirectory: false)
    )

    @Test func enableWhenNoOriginalStatusLineCreatesActionsAndUpdatesSettings() throws {
        let originalData = Data(#"{"theme":"dark"}"#.utf8)
        let plan = try ClaudeStatusLineTransform.planEnable(
            settingsData: originalData,
            configData: nil,
            paths: Self.virtualPaths,
            now: Self.now
        )

        #expect(plan.backupData == originalData)
        #expect(plan.backupURL == Self.virtualPaths.supportDirectory.appendingPathComponent("claude-settings-backup-1800000000.json"))
        let configData = try #require(plan.configData)
        let configDict = try #require(try JSONSerialization.jsonObject(with: configData) as? [String: Any])
        #expect(configDict["hadOriginalStatusLine"] as? Bool == false)
        #expect(configDict["originalCommand"] == nil)

        let updatedDict = try #require(try JSONSerialization.jsonObject(with: plan.updatedSettingsData) as? [String: Any])
        #expect(updatedDict["theme"] as? String == "dark")
        let statusLine = try #require(updatedDict["statusLine"] as? [String: Any])
        #expect(statusLine["type"] as? String == "command")
        #expect(statusLine["command"] as? String == ClaudeStatusLineTransform.shellQuotedCommand(for: Self.virtualPaths.wrapperScriptURL))

        #expect(plan.actions == [
            .createDirectory(Self.virtualPaths.supportDirectory),
            .writeFile(
                url: Self.virtualPaths.wrapperScriptURL,
                data: Data(ClaudeStatusLineTransform.wrapperScriptContent.utf8),
                permissions: 0o755
            ),
            .writeFile(url: try #require(plan.backupURL), data: originalData, permissions: nil),
            .writeFile(url: Self.virtualPaths.configURL, data: configData, permissions: nil),
            .writeFile(url: Self.virtualPaths.claudeSettingsURL, data: plan.updatedSettingsData, permissions: nil),
        ])
    }

    @Test func enableWhenSettingsFileDoesNotExistCreatesClaudeDirWithoutBackup() throws {
        let plan = try ClaudeStatusLineTransform.planEnable(
            settingsData: nil,
            configData: nil,
            paths: Self.virtualPaths,
            now: Self.now
        )

        #expect(plan.backupData == nil)
        #expect(plan.backupURL == nil)
        let configData = try #require(plan.configData)
        #expect(plan.actions == [
            .createDirectory(Self.virtualPaths.supportDirectory),
            .writeFile(
                url: Self.virtualPaths.wrapperScriptURL,
                data: Data(ClaudeStatusLineTransform.wrapperScriptContent.utf8),
                permissions: 0o755
            ),
            .createDirectory(Self.virtualPaths.claudeDirectoryURL),
            .writeFile(url: Self.virtualPaths.configURL, data: configData, permissions: nil),
            .writeFile(url: Self.virtualPaths.claudeSettingsURL, data: plan.updatedSettingsData, permissions: nil),
        ])
    }

    @Test func enableWhenOriginalStatusLineExistsPreservesFieldsAndRecordsOriginal() throws {
        let originalJSON = """
        {
          "model": "claude-opus-4-6",
          "statusLine": {
            "type": "command",
            "command": "~/.claude/my-statusline.sh --compact",
            "padding": 0
          }
        }
        """
        let plan = try ClaudeStatusLineTransform.planEnable(
            settingsData: Data(originalJSON.utf8),
            configData: nil,
            paths: Self.virtualPaths,
            now: Self.now
        )

        let configData = try #require(plan.configData)
        let configDict = try #require(try JSONSerialization.jsonObject(with: configData) as? [String: Any])
        #expect(configDict["hadOriginalStatusLine"] as? Bool == true)
        #expect(configDict["originalCommand"] as? String == "~/.claude/my-statusline.sh --compact")
        let origSL = try #require(configDict["originalStatusLine"] as? [String: Any])
        #expect(origSL["padding"] as? Int == 0)

        let updatedDict = try #require(try JSONSerialization.jsonObject(with: plan.updatedSettingsData) as? [String: Any])
        #expect(updatedDict["model"] as? String == "claude-opus-4-6")
        let updatedSL = try #require(updatedDict["statusLine"] as? [String: Any])
        #expect(updatedSL["padding"] as? Int == 0)
        #expect(updatedSL["type"] as? String == "command")
        #expect(updatedSL["command"] as? String == ClaudeStatusLineTransform.shellQuotedCommand(for: Self.virtualPaths.wrapperScriptURL))
    }

    @Test func repeatedEnableDoesNotOverwriteConfig() throws {
        let wrapperCmd = ClaudeStatusLineTransform.shellQuotedCommand(for: Self.virtualPaths.wrapperScriptURL)
        let alreadyEnabledJSON = """
        {
          "model": "claude-opus-4-6",
          "statusLine": {
            "type": "command",
            "command": "\(wrapperCmd)",
            "padding": 0
          }
        }
        """
        let existingConfig = Data(#"{"hadOriginalStatusLine":true,"enabledAt":"2026-01-01T00:00:00Z","originalCommand":"~/orig.sh"}"#.utf8)

        let plan = try ClaudeStatusLineTransform.planEnable(
            settingsData: Data(alreadyEnabledJSON.utf8),
            configData: existingConfig,
            paths: Self.virtualPaths,
            now: Self.now
        )

        #expect(plan.configData == nil)
        let writesConfig = plan.actions.contains { action in
            if case .writeFile(let url, _, _) = action {
                return url == Self.virtualPaths.configURL
            }
            return false
        }
        #expect(!writesConfig)
    }

    @Test func restoreWhenPointingToWrapperRestoresOriginalStatusLineAndCleansUpFiles() throws {
        let originalJSON = """
        {
          "model": "claude-opus-4-6",
          "statusLine": {
            "type": "command",
            "command": "~/orig.sh",
            "padding": 2
          }
        }
        """
        let enablePlan = try ClaudeStatusLineTransform.planEnable(
            settingsData: Data(originalJSON.utf8),
            configData: nil,
            paths: Self.virtualPaths,
            now: Self.now
        )

        let restorePlan = try ClaudeStatusLineTransform.planRestore(
            settingsData: enablePlan.updatedSettingsData,
            configData: enablePlan.configData,
            paths: Self.virtualPaths
        )

        #expect(restorePlan.outcome == .restored)
        let restoredData = try #require(restorePlan.updatedSettingsData)
        let restoredDict = try #require(try JSONSerialization.jsonObject(with: restoredData) as? [String: Any])
        #expect(restoredDict["model"] as? String == "claude-opus-4-6")
        let restoredSL = try #require(restoredDict["statusLine"] as? [String: Any])
        #expect(restoredSL["command"] as? String == "~/orig.sh")
        #expect(restoredSL["padding"] as? Int == 2)

        #expect(restorePlan.actions == [
            .writeFile(url: Self.virtualPaths.claudeSettingsURL, data: restoredData, permissions: nil),
            .removeFile(Self.virtualPaths.configURL),
            .removeFile(Self.virtualPaths.snapshotURL),
            .removeFile(Self.virtualPaths.wrapperScriptURL),
        ])
    }

    @Test func restoreWhenNoOriginalStatusLineRemovesStatusLineKey() throws {
        let enablePlan = try ClaudeStatusLineTransform.planEnable(
            settingsData: Data(#"{"theme":"dark"}"#.utf8),
            configData: nil,
            paths: Self.virtualPaths,
            now: Self.now
        )

        let restorePlan = try ClaudeStatusLineTransform.planRestore(
            settingsData: enablePlan.updatedSettingsData,
            configData: enablePlan.configData,
            paths: Self.virtualPaths
        )

        #expect(restorePlan.outcome == .restored)
        let restoredData = try #require(restorePlan.updatedSettingsData)
        let restoredDict = try #require(try JSONSerialization.jsonObject(with: restoredData) as? [String: Any])
        #expect(restoredDict["theme"] as? String == "dark")
        #expect(restoredDict["statusLine"] == nil)
    }

    @Test func restoreSkipsSettingsWhenUserModifiedOrRemovedStatusLine() throws {
        let configData = Data(#"{"hadOriginalStatusLine":true,"enabledAt":"2026-01-01T00:00:00Z","originalCommand":"~/orig.sh"}"#.utf8)

        let modifiedSettings = Data(#"{"theme":"dark","statusLine":{"type":"command","command":"~/new-user.sh"}}"#.utf8)
        let modifiedPlan = try ClaudeStatusLineTransform.planRestore(
            settingsData: modifiedSettings,
            configData: configData,
            paths: Self.virtualPaths
        )
        #expect(modifiedPlan.outcome == .skippedSettingsModified)
        #expect(modifiedPlan.updatedSettingsData == nil)
        #expect(modifiedPlan.actions == [
            .removeFile(Self.virtualPaths.configURL),
            .removeFile(Self.virtualPaths.snapshotURL),
            .removeFile(Self.virtualPaths.wrapperScriptURL),
        ])

        let removedSettings = Data(#"{"theme":"dark"}"#.utf8)
        let removedPlan = try ClaudeStatusLineTransform.planRestore(
            settingsData: removedSettings,
            configData: configData,
            paths: Self.virtualPaths
        )
        #expect(removedPlan.outcome == .skippedSettingsModified)
        #expect(removedPlan.updatedSettingsData == nil)
        #expect(removedPlan.actions == [
            .removeFile(Self.virtualPaths.configURL),
            .removeFile(Self.virtualPaths.snapshotURL),
            .removeFile(Self.virtualPaths.wrapperScriptURL),
        ])
    }

    @Test func invalidJSONThrowsInBothEnableAndRestore() {
        let invalid = Data("not json".utf8)
        #expect(throws: ClaudeStatusLineError.invalidSettingsJSON) {
            try ClaudeStatusLineTransform.planEnable(
                settingsData: invalid,
                configData: nil,
                paths: Self.virtualPaths,
                now: Self.now
            )
        }
        #expect(throws: ClaudeStatusLineError.invalidSettingsJSON) {
            try ClaudeStatusLineTransform.planRestore(
                settingsData: invalid,
                configData: nil,
                paths: Self.virtualPaths
            )
        }
    }

    @Test func inspectStatusReportsEnabledWrapperMissingAndNotEnabled() {
        let wrapperCmd = ClaudeStatusLineTransform.shellQuotedCommand(for: Self.virtualPaths.wrapperScriptURL)
        let enabledSettings = Data(#"{"statusLine":{"type":"command","command":"\#(wrapperCmd)"}}"#.utf8)
        let configData = Data(#"{"hadOriginalStatusLine":true,"enabledAt":"2026-01-01T00:00:00Z","originalCommand":"~/orig.sh"}"#.utf8)

        let enabled = ClaudeStatusLineTransform.inspectStatus(
            settingsData: enabledSettings,
            configData: configData,
            wrapperExists: true,
            settingsExists: true,
            claudeDirectoryExists: true,
            paths: Self.virtualPaths
        )
        #expect(enabled.state == .enabled)
        #expect(enabled.originalCommand == "~/orig.sh")

        let missing = ClaudeStatusLineTransform.inspectStatus(
            settingsData: enabledSettings,
            configData: configData,
            wrapperExists: false,
            settingsExists: true,
            claudeDirectoryExists: true,
            paths: Self.virtualPaths
        )
        #expect(missing.state == .wrapperMissing)

        let notEnabled = ClaudeStatusLineTransform.inspectStatus(
            settingsData: Data(#"{"statusLine":{"type":"command","command":"~/other.sh"}}"#.utf8),
            configData: nil,
            wrapperExists: false,
            settingsExists: true,
            claudeDirectoryExists: true,
            paths: Self.virtualPaths
        )
        #expect(notEnabled.state == .notEnabled(existingCommand: "~/other.sh"))
    }
}

/// 故障注入用檔案系統替身：包裝本機檔案系統，對指定目標路徑的寫入拋出錯誤。
private struct FailingWriteFileSystem: ClaudeStatusLineFileSystem {
    struct SimulatedWriteFailure: Error, LocalizedError {
        var errorDescription: String? { "Simulated write failure" }
    }

    let base: LocalClaudeStatusLineFileSystem = LocalClaudeStatusLineFileSystem()
    let failWriteURL: URL

    func fileExists(at url: URL) -> Bool { base.fileExists(at: url) }
    func directoryExists(at url: URL) -> Bool { base.directoryExists(at: url) }
    func readData(at url: URL) throws -> Data { try base.readData(at: url) }
    func posixPermissions(at url: URL) -> Int? { base.posixPermissions(at: url) }
    func createDirectory(at url: URL) throws { try base.createDirectory(at: url) }
    func removeItem(at url: URL) throws { try base.removeItem(at: url) }

    func writeData(_ data: Data, to url: URL, permissions: Int?) throws {
        if url.standardizedFileURL == failWriteURL.standardizedFileURL {
            throw SimulatedWriteFailure()
        }
        try base.writeData(data, to: url, permissions: permissions)
    }
}

@Suite("ClaudeStatusLineManager")
struct ClaudeStatusLineManagerTests {
    private static let now = Date(timeIntervalSince1970: 1_800_000_000)

    @Test func enableBacksUpPreservesOtherFieldsAndRestoresOriginalStatusLine() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)

        let originalJSON = """
        {
          "model": "claude-opus-4-6",
          "permissions": { "allow": ["Bash(ls)"] },
          "statusLine": {
            "type": "command",
            "command": "~/.claude/my-statusline.sh --compact",
            "padding": 0
          }
        }
        """
        try Data(originalJSON.utf8).write(to: paths.claudeSettingsURL)

        let manager = ClaudeStatusLineManager(paths: paths)
        let before = await manager.status()
        #expect(before.state == .notEnabled(existingCommand: "~/.claude/my-statusline.sh --compact"))

        let afterEnable = try await manager.enable(now: Self.now)
        #expect(afterEnable.state == .enabled)
        #expect(afterEnable.originalCommand == "~/.claude/my-statusline.sh --compact")

        // 確認備份存在且與原檔一致。
        let backupURL = paths.supportDirectory.appendingPathComponent("claude-settings-backup-1800000000.json")
        #expect(FileManager.default.fileExists(atPath: backupURL.path))
        let backupText = try String(contentsOf: backupURL, encoding: .utf8)
        #expect(backupText == originalJSON)

        // 確認 settings.json 保留所有其他欄位與 statusLine.padding。
        let updatedData = try Data(contentsOf: paths.claudeSettingsURL)
        let updatedDict = try #require(try JSONSerialization.jsonObject(with: updatedData) as? [String: Any])
        #expect(updatedDict["model"] as? String == "claude-opus-4-6")
        let permissions = try #require(updatedDict["permissions"] as? [String: Any])
        #expect(permissions["allow"] as? [String] == ["Bash(ls)"])
        let updatedStatusLine = try #require(updatedDict["statusLine"] as? [String: Any])
        #expect(updatedStatusLine["padding"] as? Int == 0)
        #expect(updatedStatusLine["type"] as? String == "command")
        #expect(updatedStatusLine["command"] as? String == ClaudeStatusLineManager.shellQuotedCommand(for: paths.wrapperScriptURL))

        // 重複啟用不得覆蓋原本記錄的 originalCommand。
        let afterReEnable = try await manager.enable(now: Self.now.addingTimeInterval(60))
        #expect(afterReEnable.state == .enabled)
        #expect(afterReEnable.originalCommand == "~/.claude/my-statusline.sh --compact")

        // 還原後應放回完整原 statusLine 並保留其他欄位。
        let afterRestoreResult = try await manager.restore()
        #expect(afterRestoreResult.outcome == .restored)
        let afterRestore = afterRestoreResult.status
        #expect(afterRestore.state == .notEnabled(existingCommand: "~/.claude/my-statusline.sh --compact"))
        #expect(!FileManager.default.fileExists(atPath: paths.configURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.wrapperScriptURL.path))

        let restoredData = try Data(contentsOf: paths.claudeSettingsURL)
        let restoredDict = try #require(try JSONSerialization.jsonObject(with: restoredData) as? [String: Any])
        #expect(restoredDict["model"] as? String == "claude-opus-4-6")
        let restoredStatusLine = try #require(restoredDict["statusLine"] as? [String: Any])
        #expect(restoredStatusLine["command"] as? String == "~/.claude/my-statusline.sh --compact")
        #expect(restoredStatusLine["padding"] as? Int == 0)
    }

    @Test func enableAndRestoreWhenNoOriginalStatusLineRemovesStatusLineKey() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)

        let originalJSON = """
        {
          "theme": "dark"
        }
        """
        try Data(originalJSON.utf8).write(to: paths.claudeSettingsURL)

        let manager = ClaudeStatusLineManager(paths: paths)
        let enabled = try await manager.enable(now: Self.now)
        #expect(enabled.state == .enabled)
        #expect(enabled.originalCommand == nil)

        let restored = try await manager.restore().status
        #expect(restored.state == .notEnabled(existingCommand: nil))

        let restoredData = try Data(contentsOf: paths.claudeSettingsURL)
        let restoredDict = try #require(try JSONSerialization.jsonObject(with: restoredData) as? [String: Any])
        #expect(restoredDict["theme"] as? String == "dark")
        #expect(restoredDict["statusLine"] == nil)
    }

    private func enableWithOriginal(_ paths: ClaudeStatusLinePaths) async throws -> ClaudeStatusLineManager {
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)
        let json = """
        {
          "theme": "dark",
          "statusLine": { "type": "command", "command": "~/orig.sh" }
        }
        """
        try Data(json.utf8).write(to: paths.claudeSettingsURL)
        let manager = ClaudeStatusLineManager(paths: paths)
        _ = try await manager.enable(now: Self.now)
        return manager
    }

    @Test func restoreWhenStillPointingToWrapperRestoresOriginal() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = try await enableWithOriginal(paths)

        let result = try await manager.restore()
        #expect(result.outcome == .restored)
        let dict = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: paths.claudeSettingsURL)) as? [String: Any])
        let statusLine = try #require(dict["statusLine"] as? [String: Any])
        #expect(statusLine["command"] as? String == "~/orig.sh")
    }

    @Test func restoreAfterUserChangedCommandLeavesSettingsUntouched() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = try await enableWithOriginal(paths)

        let userJSON = """
        {
          "theme": "dark",
          "statusLine": { "type": "command", "command": "~/new-user.sh" }
        }
        """
        try Data(userJSON.utf8).write(to: paths.claudeSettingsURL)

        let result = try await manager.restore()
        #expect(result.outcome == .skippedSettingsModified)
        #expect(try String(contentsOf: paths.claudeSettingsURL, encoding: .utf8) == userJSON)
        #expect(!FileManager.default.fileExists(atPath: paths.configURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.wrapperScriptURL.path))
    }

    @Test func restoreAfterUserRemovedStatusLineLeavesSettingsUntouched() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = try await enableWithOriginal(paths)

        let userJSON = """
        {
          "theme": "dark"
        }
        """
        try Data(userJSON.utf8).write(to: paths.claudeSettingsURL)

        let result = try await manager.restore()
        #expect(result.outcome == .skippedSettingsModified)
        #expect(try String(contentsOf: paths.claudeSettingsURL, encoding: .utf8) == userJSON)
        #expect(!FileManager.default.fileExists(atPath: paths.configURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.wrapperScriptURL.path))
    }

    @Test func invalidSettingsJSONThrowsWithoutClobberingFile() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)
        try Data("not valid json".utf8).write(to: paths.claudeSettingsURL)

        let manager = ClaudeStatusLineManager(paths: paths)
        await #expect(throws: ClaudeStatusLineError.invalidSettingsJSON) {
            try await manager.enable(now: Self.now)
        }
        #expect(try String(contentsOf: paths.claudeSettingsURL, encoding: .utf8) == "not valid json")
        #expect(!FileManager.default.fileExists(atPath: paths.wrapperScriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.configURL.path))
    }

    @Test func detectsWrapperMissingState() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = ClaudeStatusLineManager(paths: paths)
        try await manager.enable(now: Self.now)
        try FileManager.default.removeItem(at: paths.wrapperScriptURL)

        let status = await manager.status()
        #expect(status.state == .wrapperMissing)
    }

    @Test func enableRollsBackWrapperConfigAndBackupWhenWritingSettingsFails() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)

        let originalJSON = #"{"theme":"dark"}"#
        try Data(originalJSON.utf8).write(to: paths.claudeSettingsURL)

        let failingFS = FailingWriteFileSystem(failWriteURL: paths.claudeSettingsURL)
        let manager = ClaudeStatusLineManager(paths: paths, fileSystem: failingFS)

        do {
            _ = try await manager.enable(now: Self.now)
            Issue.record("Expected enable to throw when writing settings fails")
        } catch let error as ClaudeStatusLineError {
            guard case .fileOperationFailed(let operation, let path, _) = error else {
                Issue.record("Unexpected error: \(error)")
                return
            }
            #expect(operation == .writeFile)
            #expect(path == paths.claudeSettingsURL.path)
        }

        // 包裝腳本、config 與備份都已回滾移除，settings.json 維持原樣。
        let backupURL = paths.supportDirectory.appendingPathComponent("claude-settings-backup-1800000000.json")
        #expect(!FileManager.default.fileExists(atPath: paths.wrapperScriptURL.path))
        #expect(!FileManager.default.fileExists(atPath: paths.configURL.path))
        #expect(!FileManager.default.fileExists(atPath: backupURL.path))
        #expect(try String(contentsOf: paths.claudeSettingsURL, encoding: .utf8) == originalJSON)
        let status = await manager.status()
        #expect(status.state == .notEnabled(existingCommand: nil))
    }

    @Test func enableEmitsStatusChangesOnStream() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = ClaudeStatusLineManager(paths: paths)

        let stream = await manager.statusChanges()
        let collector = Task<[ClaudeStatusLineStatus], Never> {
            var received: [ClaudeStatusLineStatus] = []
            for await status in stream {
                received.append(status)
                if received.count == 2 {
                    break
                }
            }
            return received
        }

        try await manager.enable(now: Self.now)
        try await manager.restore()

        let events = await collector.value
        #expect(events.count == 2)
        #expect(events[0].state == .enabled)
        #expect(events[1].state == .notEnabled(existingCommand: nil))
    }

    @Test @MainActor func hasPromptedClaudeStatusLinePersistsAcrossSettingsInstances() {
        let store = InMemorySettingsStore()
        let first = AppSettings(store: store)
        #expect(!first.hasPromptedClaudeStatusLine)
        first.hasPromptedClaudeStatusLine = true

        let second = AppSettings(store: store)
        #expect(second.hasPromptedClaudeStatusLine)
    }
}

@Suite("ClaudeStatusLineWrapperScript")
struct ClaudeStatusLineWrapperScriptTests {
    @Test func withOriginalStatusLineForwardsExactStdinAndWritesOnlyRateLimits() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)

        // 建立一個模擬使用者原本的 statusLine 腳本，把收到的 stdin 原樣回顯。
        let origScriptURL = root.appendingPathComponent("orig-statusline.sh")
        let origScript = """
        #!/bin/sh
        INPUT="$(cat)"
        printf 'ORIG:%s' "$INPUT"
        """
        try Data(origScript.utf8).write(to: origScriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: origScriptURL.path)

        let settingsJSON = """
        {
          "statusLine": {
            "type": "command",
            "command": "\(origScriptURL.path)"
          }
        }
        """
        try Data(settingsJSON.utf8).write(to: paths.claudeSettingsURL)

        let manager = ClaudeStatusLineManager(paths: paths)
        try await manager.enable()

        let futureFiveHourReset = Int(Date().timeIntervalSince1970) + 7_200
        let futureWeeklyReset = Int(Date().timeIntervalSince1970) + 300_000
        let stdinJSON = """
        {"cwd":"/Users/secret/project","session_id":"sess-secret-123","transcript_path":"/tmp/secret.jsonl","cost":{"total_cost_usd":1.23},"rate_limits":{"five_hour":{"used_percentage":41.5,"resets_at":\(futureFiveHourReset)},"seven_day":{"used_percentage":19,"resets_at":\(futureWeeklyReset)}}}
        """

        let command = ClaudeStatusLineManager.shellQuotedCommand(for: paths.wrapperScriptURL)
        let output = try runShellCommand(command, stdin: stdinJSON)
        #expect(output.exitCode == 0)
        #expect(output.stdout == "ORIG:\(stdinJSON)")

        // 驗證快照檔只包含允許的欄位，絕不包含敏感欄位。
        let snapshotRaw = try String(contentsOf: paths.snapshotURL, encoding: .utf8)
        #expect(!snapshotRaw.contains("secret"))
        #expect(!snapshotRaw.contains("cwd"))
        #expect(!snapshotRaw.contains("session_id"))
        #expect(!snapshotRaw.contains("transcript_path"))
        #expect(!snapshotRaw.contains("total_cost_usd"))

        let parsed = try #require(ClaudeStatusLineSnapshotParser.parse(json: snapshotRaw))
        #expect(parsed.fiveHour?.usedPercent.used == 41.5)
        #expect(parsed.weekly?.usedPercent.used == 19)

        let evaluated = ClaudeStatusLineSnapshotParser.loadAndEvaluate(paths: paths, now: Date())
        #expect(evaluated.quotaStatus == .ok)
        #expect(evaluated.fiveHour?.usedPercent.used == 41.5)
        #expect(evaluated.weekly?.usedPercent.used == 19)
    }

    @Test func withoutOriginalStatusLineWritesSnapshotAndOutputsEmptyString() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        let manager = ClaudeStatusLineManager(paths: paths)
        try await manager.enable()

        let futureReset = Int(Date().timeIntervalSince1970) + 3_600
        let stdinJSON = """
        {"rate_limits":{"five_hour":{"used_percentage":62,"resets_at":\(futureReset)}}}
        """
        let command = ClaudeStatusLineManager.shellQuotedCommand(for: paths.wrapperScriptURL)
        let output = try runShellCommand(command, stdin: stdinJSON)
        #expect(output.exitCode == 0)
        #expect(output.stdout.isEmpty)

        let evaluated = ClaudeStatusLineSnapshotParser.loadAndEvaluate(paths: paths, now: Date())
        #expect(evaluated.quotaStatus == .ok)
        #expect(evaluated.fiveHour?.usedPercent.used == 62)
        #expect(evaluated.weekly == nil)
    }

    @Test func stdinWithoutRateLimitsForwardsWithoutCreatingOrOverwritingSnapshot() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)

        let origScriptURL = root.appendingPathComponent("orig-statusline.sh")
        try Data("#!/bin/sh\nprintf 'PLAIN_STATUS'\n".utf8).write(to: origScriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: origScriptURL.path)

        let settingsJSON = """
        {
          "statusLine": {
            "type": "command",
            "command": "\(origScriptURL.path)"
          }
        }
        """
        try Data(settingsJSON.utf8).write(to: paths.claudeSettingsURL)

        let manager = ClaudeStatusLineManager(paths: paths)
        try await manager.enable()

        let command = ClaudeStatusLineManager.shellQuotedCommand(for: paths.wrapperScriptURL)
        let stdinNoRateLimits = #"{"model":{"display_name":"Opus"},"workspace":{"current_dir":"/tmp"}}"#
        let output = try runShellCommand(command, stdin: stdinNoRateLimits)
        #expect(output.exitCode == 0)
        #expect(output.stdout == "PLAIN_STATUS")
        #expect(!FileManager.default.fileExists(atPath: paths.snapshotURL.path))
    }

    @Test func snapshotWriteFailureDoesNotAffectOriginalStatusLine() async throws {
        let root = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = makeTempPaths(in: root)
        try FileManager.default.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)

        let origScriptURL = root.appendingPathComponent("orig-statusline.sh")
        try Data("#!/bin/sh\nprintf 'STILL_WORKS'\n".utf8).write(to: origScriptURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: origScriptURL.path)

        let settingsJSON = """
        {
          "statusLine": {
            "type": "command",
            "command": "\(origScriptURL.path)"
          }
        }
        """
        try Data(settingsJSON.utf8).write(to: paths.claudeSettingsURL)

        let manager = ClaudeStatusLineManager(paths: paths)
        try await manager.enable()

        // 讓快照檔路徑變成一個無法被 os.replace 取代的目錄，模擬寫快照失敗。
        try FileManager.default.createDirectory(at: paths.snapshotURL, withIntermediateDirectories: true)

        let futureReset = Int(Date().timeIntervalSince1970) + 3_600
        let stdinJSON = """
        {"rate_limits":{"five_hour":{"used_percentage":50,"resets_at":\(futureReset)}}}
        """
        let command = ClaudeStatusLineManager.shellQuotedCommand(for: paths.wrapperScriptURL)
        let output = try runShellCommand(command, stdin: stdinJSON)
        #expect(output.exitCode == 0)
        #expect(output.stdout == "STILL_WORKS")
        #expect(output.stderr.isEmpty)
    }
}
