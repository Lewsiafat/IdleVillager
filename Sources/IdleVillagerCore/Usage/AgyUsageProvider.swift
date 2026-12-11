import Foundation

/// Outcome of invoking `agy usage --json` via an external process runner.
public enum AgyCommandOutcome: Hashable, Sendable {
    /// The process launched and terminated with the given exit code and raw outputs.
    case exited(exitCode: Int32, stdout: Data, stderr: Data)
    /// The `agy` executable could not be found in `PATH` or common locations.
    case executableNotFound
    /// The subprocess exceeded its allowed timeout.
    case timedOut
    /// The subprocess failed to start.
    case launchFailed
}

/// Seam for executing `agy usage --json` outside Core (implemented in the App target with `Process`).
public protocol AgyCommandRunner: Sendable {
    func runUsageJSON(timeout: TimeInterval) async -> AgyCommandOutcome
}

/// Classifies non-zero `agy usage --json` exits into non-sensitive `UsageStatus` values.
///
/// Raw stderr/stdout text is only inspected for known authentication or mode keywords and is never
/// copied into the resulting status reason.
public enum AgyUsageFailureClassifier {
    public static func classify(exitCode: Int32, stderr: Data, stdout: Data) -> UsageStatus {
        let stderrText = String(decoding: stderr, as: UTF8.self).lowercased()
        let stdoutText = String(decoding: stdout, as: UTF8.self).lowercased()
        let combined = stderrText + "\n" + stdoutText

        if containsAPIKeyModeSignal(combined) {
            return .unavailable(reason: AgyUsageReason.apiKeyModeUnsupported)
        }

        if containsUnauthenticatedSignal(combined) {
            return .unknown(reason: AgyUsageReason.notLoggedIn)
        }

        return .unavailable(reason: AgyUsageReason.nonZeroExit(code: exitCode))
    }

    private static func containsAPIKeyModeSignal(_ text: String) -> Bool {
        let keywords = [
            "api key",
            "api-key",
            "api_key",
            "apikey",
        ]
        return keywords.contains { text.contains($0) }
    }

    private static func containsUnauthenticatedSignal(_ text: String) -> Bool {
        let keywords = [
            "sign in",
            "not logged in",
            "please log in",
            "login required",
            "not authenticated",
            "unauthenticated",
            "no credentials",
        ]
        return keywords.contains { text.contains($0) }
    }
}

/// `UsageProvider` implementation for `agy` (Antigravity CLI).
///
/// Delegates subprocess execution to an injected `AgyCommandRunner` (implemented in the App target),
/// parses only allowlisted quota fields with `AgyUsageParser`, and maps all failure modes to
/// non-sensitive `.unknown` or `.unavailable` snapshots without guessing values.
public struct AgyUsageProvider: UsageProvider {
    public nonisolated let providerID: UsageProviderID = .agy

    public static let defaultTimeout: TimeInterval = 10

    private let runner: any AgyCommandRunner
    private let timeout: TimeInterval
    private let now: @Sendable () -> Date

    public init(
        runner: any AgyCommandRunner,
        timeout: TimeInterval = defaultTimeout,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.runner = runner
        self.timeout = max(1, timeout)
        self.now = now
    }

    public func fetchUsage() async throws -> [UsageSnapshot] {
        let outcome = await runner.runUsageJSON(timeout: timeout)
        let timestamp = now()

        switch outcome {
        case .executableNotFound:
            return [
                UsageSnapshot.unavailable(
                    provider: .agy,
                    reason: AgyUsageReason.executableNotFound,
                    updatedAt: timestamp
                ),
            ]
        case .timedOut:
            return [
                UsageSnapshot.unavailable(
                    provider: .agy,
                    reason: AgyUsageReason.timedOut,
                    updatedAt: timestamp
                ),
            ]
        case .launchFailed:
            return [
                UsageSnapshot.unavailable(
                    provider: .agy,
                    reason: AgyUsageReason.launchFailed,
                    updatedAt: timestamp
                ),
            ]
        case let .exited(exitCode, stdout, stderr):
            if exitCode != 0 {
                let status = AgyUsageFailureClassifier.classify(
                    exitCode: exitCode,
                    stderr: stderr,
                    stdout: stdout
                )
                return [
                    UsageSnapshot(
                        provider: .agy,
                        updatedAt: timestamp,
                        quotaStatus: status,
                        tokenStatus: status
                    ),
                ]
            }
            return AgyUsageParser.parse(data: stdout, updatedAt: timestamp).snapshots
        }
    }
}

/// Resolves the `agy` CLI executable path from `PATH` and common installation directories.
///
/// Kept in Core alongside `AgyUsageProvider` as pure path-resolution logic so `ProcessAgyCommandRunner`
/// can supply the filesystem check while unit tests cover `PATH`/tilde/fallback ordering without touching disk.
public enum AgyExecutableLocator {
    /// Returns the first executable `agy` path found in `PATH`, falling back to common locations.
    /// Returns `nil` if no executable binary is found.
    public static func resolve(
        environment: [String: String],
        homeDirectory: String,
        isExecutable: (String) -> Bool
    ) -> String? {
        var seen: Set<String> = []
        var candidates: [String] = []

        if let pathValue = environment["PATH"], !pathValue.isEmpty {
            for rawDir in pathValue.split(separator: ":") {
                let dir = expandTilde(String(rawDir), homeDirectory: homeDirectory)
                guard !dir.isEmpty else { continue }
                let trimmed = dir.hasSuffix("/") && dir != "/" ? String(dir.dropLast()) : dir
                let candidate = trimmed == "/" ? "/agy" : "\(trimmed)/agy"
                if seen.insert(candidate).inserted {
                    candidates.append(candidate)
                }
            }
        }

        for candidate in commonPaths(homeDirectory: homeDirectory) {
            if seen.insert(candidate).inserted {
                candidates.append(candidate)
            }
        }

        return candidates.first(where: isExecutable)
    }

    private static func commonPaths(homeDirectory: String) -> [String] {
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        return [
            "\(normalizedHome)/.local/bin/agy",
            "\(normalizedHome)/.antigravity/bin/agy",
            "/opt/homebrew/bin/agy",
            "/usr/local/bin/agy",
            "/usr/bin/agy",
        ]
    }

    private static func expandTilde(_ path: String, homeDirectory: String) -> String {
        let normalizedHome = homeDirectory.hasSuffix("/")
            ? String(homeDirectory.dropLast())
            : homeDirectory
        if path == "~" {
            return normalizedHome
        }
        if path.hasPrefix("~/") {
            return normalizedHome + String(path.dropFirst())
        }
        return path
    }
}
