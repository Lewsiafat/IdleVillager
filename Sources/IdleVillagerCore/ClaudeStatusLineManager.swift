import Foundation

/// Claude Code statusline 包裝腳本、設定檔、快照檔與 Claude `settings.json` 的路徑集合。
///
/// 預設使用 `~/Library/Application Support/IdleVillager/` 與 `~/.claude/settings.json`；
/// 測試時一律注入暫存目錄，絕不碰真實使用者設定檔。
public struct ClaudeStatusLinePaths: Hashable, Sendable {
    public static let wrapperFileName = "claude-statusline-wrapper.sh"
    public static let configFileName = "claude-statusline-config.json"
    public static let snapshotFileName = "claude-usage-snapshot.json"

    public var supportDirectory: URL
    public var claudeSettingsURL: URL

    public init(supportDirectory: URL, claudeSettingsURL: URL) {
        self.supportDirectory = supportDirectory
        self.claudeSettingsURL = claudeSettingsURL
    }

    /// 預設正式路徑：`~/Library/Application Support/IdleVillager/` 與 `~/.claude/settings.json`。
    public static var `default`: ClaudeStatusLinePaths {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let supportDir = home
            .appendingPathComponent("Library/Application Support/IdleVillager", isDirectory: true)
        let settingsURL = home
            .appendingPathComponent(".claude/settings.json", isDirectory: false)
        return ClaudeStatusLinePaths(
            supportDirectory: supportDir,
            claudeSettingsURL: settingsURL
        )
    }

    public var wrapperScriptURL: URL {
        supportDirectory.appendingPathComponent(Self.wrapperFileName, isDirectory: false)
    }

    public var configURL: URL {
        supportDirectory.appendingPathComponent(Self.configFileName, isDirectory: false)
    }

    public var snapshotURL: URL {
        supportDirectory.appendingPathComponent(Self.snapshotFileName, isDirectory: false)
    }

    public var claudeDirectoryURL: URL {
        claudeSettingsURL.deletingLastPathComponent()
    }
}

/// Claude Code statusline 包裝腳本的目前啟用狀態。
public struct ClaudeStatusLineStatus: Hashable, Sendable {
    public enum State: Hashable, Sendable {
        /// `settings.json` 已指向 IdleVillager 包裝腳本，且腳本檔案存在。
        case enabled
        /// 尚未啟用；`existingCommand` 為使用者原本設定的 `statusLine.command`（若有）。
        case notEnabled(existingCommand: String?)
        /// `settings.json` 指向 IdleVillager 包裝腳本，但腳本檔案遺失。
        case wrapperMissing
    }

    public var state: State
    /// 已啟用時記錄在設定檔中的原 `statusLine.command`（若原本無設定則為 nil）。
    public var originalCommand: String?
    /// `~/.claude/settings.json` 是否存在。
    public var settingsFileExists: Bool
    /// `~/.claude` 目錄是否存在。
    public var claudeDirectoryExists: Bool

    public var isEnabled: Bool {
        if case .enabled = state { return true }
        return false
    }

    public init(
        state: State,
        originalCommand: String?,
        settingsFileExists: Bool,
        claudeDirectoryExists: Bool
    ) {
        self.state = state
        self.originalCommand = originalCommand
        self.settingsFileExists = settingsFileExists
        self.claudeDirectoryExists = claudeDirectoryExists
    }
}

/// `restore()` 的結果：除了還原後的狀態，也說明是否真的動到 `settings.json`。
public struct ClaudeStatusLineRestoreResult: Hashable, Sendable {
    public enum Outcome: Hashable, Sendable {
        /// `statusLine` 仍指向包裝腳本，已放回原設定。
        case restored
        /// 使用者已自行修改或刪除 `statusLine`，未改動 `settings.json`，只移除 IdleVillager 自己的檔案。
        case skippedSettingsModified
    }

    public var status: ClaudeStatusLineStatus
    public var outcome: Outcome

    public init(status: ClaudeStatusLineStatus, outcome: Outcome) {
        self.status = status
        self.outcome = outcome
    }
}

/// 操作 Claude Code `settings.json` 或包裝腳本時可能發生的可辨識錯誤。
public enum ClaudeStatusLineError: Error, LocalizedError, Equatable, Sendable {
    public enum FileOperation: String, Equatable, Sendable {
        case createDirectory
        case readFile
        case writeFile
        case removeFile
    }

    case invalidSettingsJSON
    case fileOperationFailed(operation: FileOperation, path: String, reason: String)

    public var errorDescription: String? {
        switch self {
        case .invalidSettingsJSON:
            return L10n.text(.claudeStatusLineErrorInvalidSettingsJSON)
        case .fileOperationFailed(let operation, let path, let reason):
            return L10n.text(
                .claudeStatusLineErrorFileOperationFailed,
                ["operation": operation.rawValue, "path": path, "reason": reason]
            )
        }
    }
}

/// `ClaudeStatusLineManager` 存取本機檔案系統的接縫（seam），正式環境使用 `FileManager`，測試可注入故障。
public protocol ClaudeStatusLineFileSystem: Sendable {
    func fileExists(at url: URL) -> Bool
    func directoryExists(at url: URL) -> Bool
    func readData(at url: URL) throws -> Data
    func posixPermissions(at url: URL) -> Int?
    func createDirectory(at url: URL) throws
    func writeData(_ data: Data, to url: URL, permissions: Int?) throws
    func removeItem(at url: URL) throws
}

/// 以 `FileManager.default` 實作的本機檔案系統存取。
public struct LocalClaudeStatusLineFileSystem: ClaudeStatusLineFileSystem {
    public init() {}

    public func fileExists(at url: URL) -> Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    public func directoryExists(at url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    public func readData(at url: URL) throws -> Data {
        try Data(contentsOf: url)
    }

    public func posixPermissions(at url: URL) -> Int? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let number = attrs[.posixPermissions] as? NSNumber
        else {
            return nil
        }
        return number.intValue
    }

    public func createDirectory(at url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    public func writeData(_ data: Data, to url: URL, permissions: Int?) throws {
        try data.write(to: url, options: .atomic)
        if let permissions {
            try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
        }
    }

    public func removeItem(at url: URL) throws {
        try FileManager.default.removeItem(at: url)
    }
}

/// 管理 Claude Code statusline 包裝腳本的安裝、偵測、還原與狀態變更推播的 actor。
///
/// 所有檔案系統讀寫都在 actor 執行緒上執行，不會阻塞 main thread；
/// 轉換邏輯委派給純函式 `ClaudeStatusLineTransform`，這裡只負責依序執行動作清單、失敗時回滾與推播狀態變更。
///
/// 隱私與安全保證：
/// - 只在 `~/.claude/settings.json` 中讀取與修改 `statusLine` 欄位，保留其他所有欄位原樣。
/// - 修改 `settings.json` 前一定先建立備份檔於 `supportDirectory`。
/// - 包裝腳本只將 stdin 中的 `rate_limits.five_hour` 與 `rate_limits.seven_day`（`used_percentage`、`resets_at`）
///   加上寫入時間以原子寫入存成本機快照檔，絕不記錄 stdin 的任何其他欄位。
public actor ClaudeStatusLineManager {
    public nonisolated let paths: ClaudeStatusLinePaths
    private let fileSystem: any ClaudeStatusLineFileSystem
    private var continuations: [UUID: AsyncStream<ClaudeStatusLineStatus>.Continuation] = [:]

    public init(
        paths: ClaudeStatusLinePaths = .default,
        fileSystem: any ClaudeStatusLineFileSystem = LocalClaudeStatusLineFileSystem()
    ) {
        self.paths = paths
        self.fileSystem = fileSystem
    }

    deinit {
        for continuation in continuations.values {
            continuation.finish()
        }
    }

    /// 包裝腳本內容（委派給純轉換）。
    public nonisolated static var wrapperScriptContent: String {
        ClaudeStatusLineTransform.wrapperScriptContent
    }

    /// 將檔案路徑以單引號安全轉義（委派給純轉換）。
    public nonisolated static func shellQuotedCommand(for wrapperURL: URL) -> String {
        ClaudeStatusLineTransform.shellQuotedCommand(for: wrapperURL)
    }

    /// 供背景同步讀取端（例如 `ClaudeStatusLineSnapshotParser.loadAndEvaluate`）使用的唯讀狀態檢查。
    public nonisolated static func readStatusSync(
        paths: ClaudeStatusLinePaths,
        fileSystem: any ClaudeStatusLineFileSystem = LocalClaudeStatusLineFileSystem()
    ) -> ClaudeStatusLineStatus {
        let claudeDirExists = fileSystem.directoryExists(at: paths.claudeDirectoryURL)
        let settingsExists = fileSystem.fileExists(at: paths.claudeSettingsURL)
        let wrapperExists = fileSystem.fileExists(at: paths.wrapperScriptURL)
        let settingsData = settingsExists ? (try? fileSystem.readData(at: paths.claudeSettingsURL)) : nil
        let configData = fileSystem.fileExists(at: paths.configURL)
            ? (try? fileSystem.readData(at: paths.configURL))
            : nil

        return ClaudeStatusLineTransform.inspectStatus(
            settingsData: settingsData,
            configData: configData,
            wrapperExists: wrapperExists,
            settingsExists: settingsExists,
            claudeDirectoryExists: claudeDirExists,
            paths: paths
        )
    }

    /// 訂閱 statusline 啟用／還原後的狀態變更事件流。
    public func statusChanges() -> AsyncStream<ClaudeStatusLineStatus> {
        let id = UUID()
        return AsyncStream { continuation in
            continuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeContinuation(id: id) }
            }
        }
    }

    /// 檢查目前的啟用狀態（唯讀，不修改任何檔案，執行於 actor 背景執行緒）。
    public func status() -> ClaudeStatusLineStatus {
        Self.readStatusSync(paths: paths, fileSystem: fileSystem)
    }

    /// 取得使用者明確同意後啟用：透過純轉換規劃檔案動作並執行，任一步失敗時盡量回滾。
    @discardableResult
    public func enable(now: Date = Date()) throws -> ClaudeStatusLineStatus {
        let settingsData = try readOptionalData(at: paths.claudeSettingsURL)
        let configData = fileSystem.fileExists(at: paths.configURL)
            ? (try? fileSystem.readData(at: paths.configURL))
            : nil

        let plan = try ClaudeStatusLineTransform.planEnable(
            settingsData: settingsData,
            configData: configData,
            paths: paths,
            now: now
        )

        try executeWithRollback(plan.actions)

        let updatedStatus = status()
        notifyStatusChanged(updatedStatus)
        return updatedStatus
    }

    /// 還原 Claude Code 的 `statusLine` 設定並清理 IdleVillager 檔案；任一步失敗時盡量回滾。
    @discardableResult
    public func restore() throws -> ClaudeStatusLineRestoreResult {
        let settingsData = try readOptionalData(at: paths.claudeSettingsURL)
        let configData = fileSystem.fileExists(at: paths.configURL)
            ? (try? fileSystem.readData(at: paths.configURL))
            : nil

        let plan = try ClaudeStatusLineTransform.planRestore(
            settingsData: settingsData,
            configData: configData,
            paths: paths
        )

        try executeWithRollback(plan.actions)

        let updatedStatus = status()
        notifyStatusChanged(updatedStatus)
        return ClaudeStatusLineRestoreResult(status: updatedStatus, outcome: plan.outcome)
    }

    // MARK: - Private Helpers

    private enum RollbackStep {
        case removeFile(URL)
        case restoreFile(url: URL, data: Data, permissions: Int?)
    }

    private func readOptionalData(at url: URL) throws -> Data? {
        guard fileSystem.fileExists(at: url) else { return nil }
        do {
            return try fileSystem.readData(at: url)
        } catch {
            throw ClaudeStatusLineError.fileOperationFailed(
                operation: .readFile,
                path: url.path,
                reason: error.localizedDescription
            )
        }
    }

    private func executeWithRollback(_ actions: [ClaudeStatusLineFileAction]) throws {
        var rollbackStack: [RollbackStep] = []

        for action in actions {
            do {
                switch action {
                case .createDirectory(let url):
                    try fileSystem.createDirectory(at: url)

                case .writeFile(let url, let data, let permissions):
                    let rollbackStep: RollbackStep
                    if fileSystem.fileExists(at: url),
                       let previousData = try? fileSystem.readData(at: url)
                    {
                        let previousPermissions = fileSystem.posixPermissions(at: url)
                        rollbackStep = .restoreFile(
                            url: url,
                            data: previousData,
                            permissions: previousPermissions
                        )
                    } else {
                        rollbackStep = .removeFile(url)
                    }

                    try fileSystem.writeData(data, to: url, permissions: permissions)
                    rollbackStack.append(rollbackStep)

                case .removeFile(let url):
                    guard fileSystem.fileExists(at: url) else { continue }
                    let previousData = try? fileSystem.readData(at: url)
                    let previousPermissions = fileSystem.posixPermissions(at: url)
                    try fileSystem.removeItem(at: url)
                    if let previousData {
                        rollbackStack.append(
                            .restoreFile(
                                url: url,
                                data: previousData,
                                permissions: previousPermissions
                            )
                        )
                    }
                }
            } catch {
                performRollback(rollbackStack)
                let operation: ClaudeStatusLineError.FileOperation
                let path: String
                switch action {
                case .createDirectory(let url):
                    operation = .createDirectory
                    path = url.path
                case .writeFile(let url, _, _):
                    operation = .writeFile
                    path = url.path
                case .removeFile(let url):
                    operation = .removeFile
                    path = url.path
                }
                throw ClaudeStatusLineError.fileOperationFailed(
                    operation: operation,
                    path: path,
                    reason: error.localizedDescription
                )
            }
        }
    }

    private func performRollback(_ steps: [RollbackStep]) {
        for step in steps.reversed() {
            switch step {
            case .removeFile(let url):
                try? fileSystem.removeItem(at: url)
            case .restoreFile(let url, let data, let permissions):
                try? fileSystem.writeData(data, to: url, permissions: permissions)
            }
        }
    }

    private func removeContinuation(id: UUID) {
        continuations.removeValue(forKey: id)
    }

    private func notifyStatusChanged(_ status: ClaudeStatusLineStatus) {
        for continuation in continuations.values {
            continuation.yield(status)
        }
    }
}
