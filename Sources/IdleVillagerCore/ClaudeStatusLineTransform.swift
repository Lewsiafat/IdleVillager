import Foundation

/// 對本機檔案系統執行的單一原子步驟，由純轉換產生、由 `ClaudeStatusLineManager` 依序執行與回滾。
public enum ClaudeStatusLineFileAction: Equatable, Sendable {
    case createDirectory(URL)
    case writeFile(url: URL, data: Data, permissions: Int? = nil)
    case removeFile(URL)
}

/// `enable` 純轉換的輸出：包含新設定內容、選配設定檔／備份內容與依序執行的檔案動作清單。
public struct ClaudeStatusLineEnablePlan: Equatable, Sendable {
    public var updatedSettingsData: Data
    public var configData: Data?
    public var backupData: Data?
    public var backupURL: URL?
    public var actions: [ClaudeStatusLineFileAction]

    public init(
        updatedSettingsData: Data,
        configData: Data?,
        backupData: Data?,
        backupURL: URL?,
        actions: [ClaudeStatusLineFileAction]
    ) {
        self.updatedSettingsData = updatedSettingsData
        self.configData = configData
        self.backupData = backupData
        self.backupURL = backupURL
        self.actions = actions
    }
}

/// `restore` 純轉換的輸出：包含是否修改 `settings.json` 的判定、新設定內容（若有）與檔案動作清單。
public struct ClaudeStatusLineRestorePlan: Equatable, Sendable {
    public var outcome: ClaudeStatusLineRestoreResult.Outcome
    public var updatedSettingsData: Data?
    public var actions: [ClaudeStatusLineFileAction]

    public init(
        outcome: ClaudeStatusLineRestoreResult.Outcome,
        updatedSettingsData: Data?,
        actions: [ClaudeStatusLineFileAction]
    ) {
        self.outcome = outcome
        self.updatedSettingsData = updatedSettingsData
        self.actions = actions
    }
}

/// 不碰檔案系統的 Claude Code statusline 純轉換。
///
/// 負責解析與合併 `settings.json`、組裝包裝腳本與設定檔內容、決定備份與刪檔動作，
/// 以及從唯讀位元組推導目前的啟用狀態。
public enum ClaudeStatusLineTransform {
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

    /// 依已讀取的 `settings.json`、`config` 與檔案存在狀態推導目前的啟用狀態。
    public static func inspectStatus(
        settingsData: Data?,
        configData: Data?,
        wrapperExists: Bool,
        settingsExists: Bool,
        claudeDirectoryExists: Bool,
        paths: ClaudeStatusLinePaths
    ) -> ClaudeStatusLineStatus {
        let existingCommand: String?
        if let settingsData, let settingsObject = try? decodeJSONObject(settingsData) {
            existingCommand = extractCommand(from: settingsObject["statusLine"])
        } else {
            existingCommand = nil
        }

        let config = configData.flatMap { try? JSONDecoder().decode(StoredConfig.self, from: $0) }
        let configOriginalCommand = config?.originalCommand.flatMap(nonEmptyTrimmed)

        if let existingCommand, isOurWrapperCommand(existingCommand, paths: paths) {
            return ClaudeStatusLineStatus(
                state: wrapperExists ? .enabled : .wrapperMissing,
                originalCommand: configOriginalCommand,
                settingsFileExists: settingsExists,
                claudeDirectoryExists: claudeDirectoryExists
            )
        }

        return ClaudeStatusLineStatus(
            state: .notEnabled(existingCommand: existingCommand),
            originalCommand: configOriginalCommand,
            settingsFileExists: settingsExists,
            claudeDirectoryExists: claudeDirectoryExists
        )
    }

    /// 規劃啟用流程：驗證既有 `settings.json`、組裝備份／設定檔／新設定內容與檔案動作清單。
    public static func planEnable(
        settingsData: Data?,
        configData: Data? = nil,
        paths: ClaudeStatusLinePaths,
        now: Date
    ) throws -> ClaudeStatusLineEnablePlan {
        var settingsObject: [String: JSONValue]
        let backupURL: URL?
        let backupData: Data?

        if let settingsData {
            settingsObject = try decodeJSONObject(settingsData)
            let timestamp = Int(now.timeIntervalSince1970)
            backupURL = paths.supportDirectory.appendingPathComponent(
                "claude-settings-backup-\(timestamp).json",
                isDirectory: false
            )
            backupData = settingsData
        } else {
            settingsObject = [:]
            backupURL = nil
            backupData = nil
        }

        let existingStatusLine = settingsObject["statusLine"]
        let existingCommand = extractCommand(from: existingStatusLine)
        let alreadyPointingToUs = existingCommand.map { isOurWrapperCommand($0, paths: paths) } ?? false

        let newConfigData: Data?
        if !alreadyPointingToUs {
            let config = StoredConfig(
                hadOriginalStatusLine: existingStatusLine != nil,
                enabledAt: ISO8601DateFormatter().string(from: now),
                originalCommand: existingCommand,
                originalStatusLine: existingStatusLine,
                backupPath: backupURL?.path
            )
            newConfigData = try encodeJSON(config)
        } else {
            _ = configData
            newConfigData = nil
        }

        var updatedStatusLine = existingStatusLine?.objectValue ?? [:]
        if updatedStatusLine["type"] == nil {
            updatedStatusLine["type"] = .string("command")
        }
        updatedStatusLine["command"] = .string(shellQuotedCommand(for: paths.wrapperScriptURL))
        settingsObject["statusLine"] = .object(updatedStatusLine)

        let updatedSettingsData = try encodeJSON(JSONValue.object(settingsObject))

        var actions: [ClaudeStatusLineFileAction] = [
            .createDirectory(paths.supportDirectory),
            .writeFile(
                url: paths.wrapperScriptURL,
                data: Data(wrapperScriptContent.utf8),
                permissions: 0o755
            ),
        ]

        if let backupURL, let backupData {
            actions.append(.writeFile(url: backupURL, data: backupData, permissions: nil))
        } else {
            actions.append(.createDirectory(paths.claudeDirectoryURL))
        }

        if let newConfigData {
            actions.append(.writeFile(url: paths.configURL, data: newConfigData, permissions: nil))
        }

        actions.append(.writeFile(url: paths.claudeSettingsURL, data: updatedSettingsData, permissions: nil))

        return ClaudeStatusLineEnablePlan(
            updatedSettingsData: updatedSettingsData,
            configData: newConfigData,
            backupData: backupData,
            backupURL: backupURL,
            actions: actions
        )
    }

    /// 規劃還原流程：若 `statusLine` 仍指向包裝腳本則放回原設定，否則不改動 `settings.json`、只清理 IdleVillager 檔案。
    public static func planRestore(
        settingsData: Data?,
        configData: Data?,
        paths: ClaudeStatusLinePaths
    ) throws -> ClaudeStatusLineRestorePlan {
        let config = configData.flatMap { try? JSONDecoder().decode(StoredConfig.self, from: $0) }
        var outcome: ClaudeStatusLineRestoreResult.Outcome = .restored
        var updatedSettingsData: Data?
        var actions: [ClaudeStatusLineFileAction] = []

        if let settingsData {
            var settingsObject = try decodeJSONObject(settingsData)
            let stillOurs = extractCommand(from: settingsObject["statusLine"])
                .map { isOurWrapperCommand($0, paths: paths) } ?? false

            if !stillOurs {
                outcome = .skippedSettingsModified
            } else {
                if config?.hadOriginalStatusLine == true, let originalStatusLine = config?.originalStatusLine {
                    settingsObject["statusLine"] = originalStatusLine
                } else if let originalCommand = config?.originalCommand.flatMap(nonEmptyTrimmed) {
                    settingsObject["statusLine"] = .object([
                        "type": .string("command"),
                        "command": .string(originalCommand),
                    ])
                } else {
                    settingsObject.removeValue(forKey: "statusLine")
                }

                let encoded = try encodeJSON(JSONValue.object(settingsObject))
                updatedSettingsData = encoded
                actions.append(.writeFile(url: paths.claudeSettingsURL, data: encoded, permissions: nil))
            }
        }

        // 清理包裝設定檔、快照檔與包裝腳本（保留備份檔供使用者需要時手動查閱）。
        actions.append(.removeFile(paths.configURL))
        actions.append(.removeFile(paths.snapshotURL))
        actions.append(.removeFile(paths.wrapperScriptURL))

        return ClaudeStatusLineRestorePlan(
            outcome: outcome,
            updatedSettingsData: updatedSettingsData,
            actions: actions
        )
    }

    // MARK: - Internal Helpers

    private struct StoredConfig: Equatable, Sendable, Codable {
        var hadOriginalStatusLine: Bool
        var enabledAt: String
        var originalCommand: String?
        var originalStatusLine: JSONValue?
        var backupPath: String?
    }

    private enum JSONValue: Equatable, Sendable, Codable {
        case null
        case bool(Bool)
        case int(Int)
        case double(Double)
        case string(String)
        case array([JSONValue])
        case object([String: JSONValue])

        var objectValue: [String: JSONValue]? {
            if case .object(let dict) = self { return dict }
            return nil
        }

        var stringValue: String? {
            if case .string(let value) = self { return value }
            return nil
        }

        init(from decoder: Decoder) throws {
            let container = try decoder.singleValueContainer()
            if container.decodeNil() {
                self = .null
            } else if let value = try? container.decode(Bool.self) {
                self = .bool(value)
            } else if let value = try? container.decode(Int.self) {
                self = .int(value)
            } else if let value = try? container.decode(Double.self) {
                self = .double(value)
            } else if let value = try? container.decode(String.self) {
                self = .string(value)
            } else if let value = try? container.decode([JSONValue].self) {
                self = .array(value)
            } else if let value = try? container.decode([String: JSONValue].self) {
                self = .object(value)
            } else {
                throw DecodingError.dataCorruptedError(
                    in: container,
                    debugDescription: "Unsupported JSON value"
                )
            }
        }

        func encode(to encoder: Encoder) throws {
            var container = encoder.singleValueContainer()
            switch self {
            case .null:
                try container.encodeNil()
            case .bool(let value):
                try container.encode(value)
            case .int(let value):
                try container.encode(value)
            case .double(let value):
                try container.encode(value)
            case .string(let value):
                try container.encode(value)
            case .array(let value):
                try container.encode(value)
            case .object(let value):
                try container.encode(value)
            }
        }
    }

    private static func decodeJSONObject(_ data: Data) throws -> [String: JSONValue] {
        guard let parsed = try? JSONDecoder().decode(JSONValue.self, from: data),
              case .object(let dict) = parsed
        else {
            throw ClaudeStatusLineError.invalidSettingsJSON
        }
        return dict
    }

    private static func encodeJSON<T: Encodable>(_ value: T) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        return try encoder.encode(value)
    }

    private static func extractCommand(from statusLine: JSONValue?) -> String? {
        guard let dict = statusLine?.objectValue,
              let command = dict["command"]?.stringValue
        else {
            return nil
        }
        return nonEmptyTrimmed(command)
    }

    private static func nonEmptyTrimmed(_ value: String) -> String? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    private static func isOurWrapperCommand(_ command: String, paths: ClaudeStatusLinePaths) -> Bool {
        let trimmed = command.trimmingCharacters(in: .whitespacesAndNewlines)
        let unquoted = stripOuterQuotes(trimmed)
        let expectedPath = paths.wrapperScriptURL.standardizedFileURL.path
        let candidatePath = URL(fileURLWithPath: unquoted).standardizedFileURL.path
        return candidatePath == expectedPath
            || trimmed == shellQuotedCommand(for: paths.wrapperScriptURL)
    }

    private static func stripOuterQuotes(_ value: String) -> String {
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
