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

/// 操作 Claude Code `settings.json` 或包裝腳本時可能發生的錯誤。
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

public enum ClaudeStatusLineError: Error, LocalizedError, Equatable, Sendable {
    case invalidSettingsJSON

    public var errorDescription: String? {
        switch self {
        case .invalidSettingsJSON:
            L10n.text(.claudeStatusLineErrorInvalidSettingsJSON)
        }
    }
}

/// 管理 Claude Code statusline 包裝腳本的安裝、偵測與還原。
///
/// 隱私與安全保證：
/// - 只在 `~/.claude/settings.json` 中讀取與修改 `statusLine` 欄位，保留其他所有欄位原樣。
/// - 修改 `settings.json` 前一定先建立備份檔於 `supportDirectory`。
/// - 包裝腳本只將 stdin 中的 `rate_limits.five_hour` 與 `rate_limits.seven_day`（`used_percentage`、`resets_at`）
///   加上寫入時間以原子寫入存成本機快照檔，絕不記錄 stdin 的任何其他欄位。
public struct ClaudeStatusLineManager: Sendable {
    public let paths: ClaudeStatusLinePaths

    public static var live: ClaudeStatusLineManager {
        ClaudeStatusLineManager(paths: .default)
    }

    public init(paths: ClaudeStatusLinePaths = .default) {
        self.paths = paths
    }

    /// 包裝腳本內容。以 `python3 -c` 執行（不使用 heredoc 以保留 stdin 給 Python 讀取），
    /// 寫快照失敗不影響原 statusLine 的標準輸出、標準錯誤與結束碼。
    public static let wrapperScriptContent: String = """
    #!/bin/sh
    # IdleVillager Claude Code statusline wrapper.
    # Reads statusline JSON from stdin, writes ONLY rate_limits (used_percentage, resets_at)
    # and updated_at to a local snapshot file atomically, then forwards exact stdin
    # to the user's original statusLine command (if configured).
    # Never logs or stores any other fields from stdin.

    SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
    SUPPORT_DIR="${IDLEVILLAGER_SUPPORT_DIR:-$SCRIPT_DIR}"
    CONFIG_FILE="$SUPPORT_DIR/claude-statusline-config.json"
    SNAPSHOT_FILE="$SUPPORT_DIR/claude-usage-snapshot.json"

    PYTHON_BIN=""
    if [ -x /usr/bin/python3 ]; then
        PYTHON_BIN="/usr/bin/python3"
    elif command -v python3 >/dev/null 2>&1; then
        PYTHON_BIN="$(command -v python3)"
    fi

    if [ -z "$PYTHON_BIN" ]; then
        exit 0
    fi

    exec "$PYTHON_BIN" -c '
    import json, os, subprocess, sys, tempfile, time

    config_path = sys.argv[1]
    snapshot_path = sys.argv[2]
    self_path = os.path.realpath(sys.argv[3])

    raw_stdin = sys.stdin.buffer.read()

    try:
        data = json.loads(raw_stdin.decode("utf-8"))
        if isinstance(data, dict):
            rate_limits = data.get("rate_limits")
            if isinstance(rate_limits, dict):
                snapshot = {"updated_at": time.time()}
                has_window = False
                for key in ("five_hour", "seven_day"):
                    win = rate_limits.get(key)
                    if isinstance(win, dict):
                        used = win.get("used_percentage")
                        resets = win.get("resets_at")
                        entry = {}
                        if isinstance(used, (int, float)) and not isinstance(used, bool):
                            entry["used_percentage"] = float(used)
                        if isinstance(resets, (int, float)) and not isinstance(resets, bool):
                            entry["resets_at"] = float(resets)
                        if "used_percentage" in entry:
                            snapshot[key] = entry
                            has_window = True
                if has_window:
                    snap_dir = os.path.dirname(snapshot_path) or "."
                    os.makedirs(snap_dir, exist_ok=True)
                    fd, tmp_path = tempfile.mkstemp(prefix=".claude-usage-", suffix=".tmp", dir=snap_dir)
                    try:
                        with os.fdopen(fd, "w", encoding="utf-8") as f:
                            json.dump(snapshot, f, separators=(",", ":"))
                        os.replace(tmp_path, snapshot_path)
                    except Exception:
                        try:
                            os.unlink(tmp_path)
                        except OSError:
                            pass
    except Exception:
        pass

    original_cmd = None
    try:
        with open(config_path, "r", encoding="utf-8") as f:
            cfg = json.load(f)
        if isinstance(cfg, dict):
            cmd = cfg.get("originalCommand")
            if isinstance(cmd, str) and cmd.strip():
                original_cmd = cmd.strip()
    except Exception:
        pass

    if not original_cmd:
        sys.exit(0)

    stripped_cmd = original_cmd.strip("\\x27\\\"")
    try:
        if os.path.realpath(stripped_cmd) == self_path:
            sys.exit(0)
    except Exception:
        pass

    proc = subprocess.run(["/bin/sh", "-c", original_cmd], input=raw_stdin)
    sys.exit(proc.returncode)
    ' "$CONFIG_FILE" "$SNAPSHOT_FILE" "$0"
    """

    /// 將檔案路徑以單引號安全轉義，確保含空白（如 `Application Support`）的路徑在 `/bin/sh -c` 下正確執行。
    public static func shellQuotedCommand(for wrapperURL: URL) -> String {
        let path = wrapperURL.path
        let escaped = path.replacingOccurrences(of: "'", with: "'\\''")
        return "'\(escaped)'"
    }

    /// 檢查目前的啟用狀態（唯讀，不修改任何檔案）。
    public func status() -> ClaudeStatusLineStatus {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        let claudeDirExists = fm.fileExists(atPath: paths.claudeDirectoryURL.path, isDirectory: &isDir) && isDir.boolValue
        let settingsExists = fm.fileExists(atPath: paths.claudeSettingsURL.path)
        let wrapperExists = fm.fileExists(atPath: paths.wrapperScriptURL.path)

        let existingCommand = readCurrentStatusLineCommand()
        let configOriginalCommand = readConfigOriginalCommand()

        if let existingCommand, isOurWrapperCommand(existingCommand) {
            return ClaudeStatusLineStatus(
                state: wrapperExists ? .enabled : .wrapperMissing,
                originalCommand: configOriginalCommand,
                settingsFileExists: settingsExists,
                claudeDirectoryExists: claudeDirExists
            )
        }

        return ClaudeStatusLineStatus(
            state: .notEnabled(existingCommand: existingCommand),
            originalCommand: configOriginalCommand,
            settingsFileExists: settingsExists,
            claudeDirectoryExists: claudeDirExists
        )
    }

    /// 取得使用者明確同意後啟用：安裝包裝腳本、備份 `settings.json`、寫入包裝設定檔並只更新 `statusLine.command`。
    @discardableResult
    public func enable(now: Date = Date()) throws -> ClaudeStatusLineStatus {
        let fm = FileManager.default
        try fm.createDirectory(at: paths.supportDirectory, withIntermediateDirectories: true)

        // 1. 寫入包裝腳本並設定可執行權限（0755）。
        let scriptData = Data(Self.wrapperScriptContent.utf8)
        try scriptData.write(to: paths.wrapperScriptURL, options: .atomic)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: paths.wrapperScriptURL.path)

        // 2. 讀取既有 settings.json（若存在）並在修改前建立備份。
        var settingsObject: [String: Any]
        var backupPath: String?

        if fm.fileExists(atPath: paths.claudeSettingsURL.path) {
            let rawData = try Data(contentsOf: paths.claudeSettingsURL)
            guard let parsed = try? JSONSerialization.jsonObject(with: rawData),
                  let dict = parsed as? [String: Any]
            else {
                throw ClaudeStatusLineError.invalidSettingsJSON
            }
            settingsObject = dict

            let timestamp = Int(now.timeIntervalSince1970)
            let backupURL = paths.supportDirectory.appendingPathComponent(
                "claude-settings-backup-\(timestamp).json",
                isDirectory: false
            )
            try rawData.write(to: backupURL, options: .atomic)
            backupPath = backupURL.path
        } else {
            try fm.createDirectory(at: paths.claudeDirectoryURL, withIntermediateDirectories: true)
            settingsObject = [:]
        }

        // 3. 若目前尚未指向我們的包裝腳本，記錄原本的 statusLine 到設定檔（重複啟用時不覆蓋原紀錄）。
        let existingStatusLine = settingsObject["statusLine"]
        let existingCommand = extractCommand(from: existingStatusLine)
        let alreadyPointingToUs = existingCommand.map(isOurWrapperCommand) ?? false

        if !alreadyPointingToUs {
            var configDict: [String: Any] = [
                "hadOriginalStatusLine": existingStatusLine != nil,
                "enabledAt": ISO8601DateFormatter().string(from: now),
            ]
            if let existingCommand {
                configDict["originalCommand"] = existingCommand
            }
            if let existingStatusLine {
                configDict["originalStatusLine"] = existingStatusLine
            }
            if let backupPath {
                configDict["backupPath"] = backupPath
            }
            let configData = try JSONSerialization.data(
                withJSONObject: configDict,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try configData.write(to: paths.configURL, options: .atomic)
        }

        // 4. 只更新 statusLine.command（保留 statusLine 其他欄位與 settings.json 所有其他頂層欄位）。
        var updatedStatusLine = (existingStatusLine as? [String: Any]) ?? [:]
        if updatedStatusLine["type"] == nil {
            updatedStatusLine["type"] = "command"
        }
        updatedStatusLine["command"] = Self.shellQuotedCommand(for: paths.wrapperScriptURL)
        settingsObject["statusLine"] = updatedStatusLine

        let updatedData = try JSONSerialization.data(
            withJSONObject: settingsObject,
            options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        )
        try updatedData.write(to: paths.claudeSettingsURL, options: .atomic)

        return status()
    }

    /// 還原 Claude Code 的 `statusLine` 設定：放回原本的 `statusLine`（若原本無設定則移除），並清理包裝設定與快照檔。
    /// 若目前 `statusLine` 已不指向包裝腳本（使用者自行修改或刪除），不改動 `settings.json`，只清理 IdleVillager 自己的檔案。
    @discardableResult
    public func restore() throws -> ClaudeStatusLineRestoreResult {
        let fm = FileManager.default
        let config = readConfigDictionary()
        var outcome: ClaudeStatusLineRestoreResult.Outcome = .restored

        if fm.fileExists(atPath: paths.claudeSettingsURL.path) {
            let rawData = try Data(contentsOf: paths.claudeSettingsURL)
            guard let parsed = try? JSONSerialization.jsonObject(with: rawData),
                  var settingsObject = parsed as? [String: Any]
            else {
                throw ClaudeStatusLineError.invalidSettingsJSON
            }

            let stillOurs = extractCommand(from: settingsObject["statusLine"]).map(isOurWrapperCommand) ?? false
            if !stillOurs {
                outcome = .skippedSettingsModified
            } else {
            let hadOriginal = (config?["hadOriginalStatusLine"] as? Bool) ?? false
            if hadOriginal, let originalStatusLine = config?["originalStatusLine"] {
                settingsObject["statusLine"] = originalStatusLine
            } else if let originalCommand = config?["originalCommand"] as? String, !originalCommand.isEmpty {
                settingsObject["statusLine"] = [
                    "type": "command",
                    "command": originalCommand,
                ]
            } else {
                // 原本無 statusLine，且目前指向我們的包裝腳本（或沒有紀錄）：直接移除 statusLine 欄位。
                if let currentCommand = extractCommand(from: settingsObject["statusLine"]),
                   isOurWrapperCommand(currentCommand)
                {
                    settingsObject.removeValue(forKey: "statusLine")
                } else if config != nil {
                    settingsObject.removeValue(forKey: "statusLine")
                }
            }

            let updatedData = try JSONSerialization.data(
                withJSONObject: settingsObject,
                options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            )
            try updatedData.write(to: paths.claudeSettingsURL, options: .atomic)
            }
        }

        // 清理包裝設定檔、快照檔與包裝腳本（保留備份檔供使用者需要時手動查閱）。
        try? fm.removeItem(at: paths.configURL)
        try? fm.removeItem(at: paths.snapshotURL)
        try? fm.removeItem(at: paths.wrapperScriptURL)

        return ClaudeStatusLineRestoreResult(status: status(), outcome: outcome)
    }

    private func readCurrentStatusLineCommand() -> String? {
        guard let data = try? Data(contentsOf: paths.claudeSettingsURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return extractCommand(from: json["statusLine"])
    }

    private func extractCommand(from statusLine: Any?) -> String? {
        if let dict = statusLine as? [String: Any],
           let command = dict["command"] as? String
        {
            let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? nil : trimmed
        }
        return nil
    }

    private func readConfigDictionary() -> [String: Any]? {
        guard let data = try? Data(contentsOf: paths.configURL),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else {
            return nil
        }
        return json
    }

    private func readConfigOriginalCommand() -> String? {
        guard let dict = readConfigDictionary(),
              let cmd = dict["originalCommand"] as? String
        else {
            return nil
        }
        let trimmed = cmd.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private func isOurWrapperCommand(_ command: String) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let unquoted = stripOuterQuotes(trimmed)
        let expectedPath = paths.wrapperScriptURL.standardizedFileURL.path
        let candidatePath = URL(fileURLWithPath: unquoted).standardizedFileURL.path
        return candidatePath == expectedPath
            || trimmed == Self.shellQuotedCommand(for: paths.wrapperScriptURL)
    }

    private func stripOuterQuotes(_ value: String) -> String {
        guard value.count >= 2 else { return value }
        if (value.hasPrefix("'") && value.hasSuffix("'"))
            || (value.hasPrefix("\"") && value.hasSuffix("\""))
        {
            return String(value.dropFirst().dropLast())
                .replacingOccurrences(of: "'\\''", with: "'")
        }
        return value
    }
}
