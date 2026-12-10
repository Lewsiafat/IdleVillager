import Foundation
import OSLog

/// Canonical model group identifiers produced by the agy usage parser.
public enum AgyModelGroup {
    public static let gemini = "Gemini"
    public static let claudeGPT = "Claude / GPT"

    public static var localizedGemini: String { L10n.text(.usageModelGroupGemini) }
    public static var localizedClaudeGPT: String { L10n.text(.usageModelGroupClaudeGPT) }
}

/// Non-sensitive, user-readable reasons for agy unknown or unavailable snapshots.
public enum AgyUsageReason {
    public static var notLoggedIn: String { L10n.text(.usageAgyNotLoggedIn) }
    public static var apiKeyModeUnsupported: String { L10n.text(.usageAgyAPIKeyModeUnsupported) }
    public static var executableNotFound: String { L10n.text(.usageAgyExecutableNotFound) }
    public static var timedOut: String { L10n.text(.usageAgyTimedOut) }
    public static var launchFailed: String { L10n.text(.usageAgyLaunchFailed) }
    public static var invalidJSON: String { L10n.text(.usageAgyInvalidJSON) }
    public static var commandStatusNotSuccess: String { L10n.text(.usageAgyCommandStatusNotSuccess) }
    public static var noQuotaData: String { L10n.text(.usageAgyNoQuotaData) }
    public static var tokensNotSupported: String { L10n.text(.usageAgyTokensNotSupported) }

    public static func nonZeroExit(code: Int32) -> String {
        L10n.text(.usageAgyNonZeroExit, ["code": String(code)])
    }
}

/// Output of parsing `agy usage --json` stdout data.
public struct AgyUsageParseResult: Hashable, Sendable {
    /// Parsed snapshots (either one or more `.ok` group snapshots, or a single `.unknown` snapshot).
    public let snapshots: [UsageSnapshot]
    /// Bucket IDs that were ignored because they are not in the known allowlist or had invalid fields.
    public let ignoredBucketIDs: [String]

    public init(snapshots: [UsageSnapshot], ignoredBucketIDs: [String] = []) {
        self.snapshots = snapshots
        self.ignoredBucketIDs = ignoredBucketIDs
    }
}

/// Strict allowlist parser for `agy usage --json` output.
///
/// Only decodes `status` and `command.data.groups[].buckets[]` quota fields.
/// Explicitly ignores `conversation_id`, `response`, and all other non-usage fields.
public enum AgyUsageParser {
    private static let logger = Logger(subsystem: "com.idlevillager.core", category: "AgyUsageParser")

    private enum KnownBucket: String {
        case geminiWeekly = "gemini-weekly"
        case geminiFiveHour = "gemini-5h"
        case thirdPartyWeekly = "3p-weekly"
        case thirdPartyFiveHour = "3p-5h"

        var modelGroup: String {
            switch self {
            case .geminiWeekly, .geminiFiveHour:
                return AgyModelGroup.gemini
            case .thirdPartyWeekly, .thirdPartyFiveHour:
                return AgyModelGroup.claudeGPT
            }
        }

        var expectedWindow: String {
            switch self {
            case .geminiWeekly, .thirdPartyWeekly:
                return "weekly"
            case .geminiFiveHour, .thirdPartyFiveHour:
                return "5h"
            }
        }

        var isFiveHour: Bool {
            switch self {
            case .geminiFiveHour, .thirdPartyFiveHour:
                return true
            case .geminiWeekly, .thirdPartyWeekly:
                return false
            }
        }
    }

    // MARK: - Allowlist Decodable Wire Types

    private struct WireEnvelope: Decodable {
        let status: String?
        let command: WireCommand?
    }

    private struct WireCommand: Decodable {
        let name: String?
        let data: WireCommandData?
    }

    private struct WireCommandData: Decodable {
        let groups: [WireGroup]?
    }

    private struct WireGroup: Decodable {
        let name: String?
        let description: String?
        let buckets: [WireBucket]?
    }

    private struct WireBucket: Decodable {
        let id: String?
        let name: String?
        let description: String?
        let window: String?
        let remainingFraction: Double?
        let resetTime: String?

        enum CodingKeys: String, CodingKey {
            case id
            case name
            case description
            case window
            case remainingFraction = "remaining_fraction"
            case resetTime = "reset_time"
        }
    }

    private struct GroupAccumulator {
        var fiveHour: QuotaWindow?
        var weekly: QuotaWindow?

        var hasAnyWindow: Bool {
            fiveHour != nil || weekly != nil
        }
    }

    /// Parses raw stdout JSON bytes from `agy usage --json` into Core `UsageSnapshot` values.
    ///
    /// Never includes raw JSON content in returned reasons or log messages.
    public static func parse(data: Data, updatedAt: Date) -> AgyUsageParseResult {
        guard !data.isEmpty else {
            return AgyUsageParseResult(
                snapshots: [
                    UsageSnapshot.unknown(
                        provider: .agy,
                        reason: AgyUsageReason.invalidJSON,
                        updatedAt: updatedAt
                    ),
                ]
            )
        }

        let envelope: WireEnvelope
        do {
            envelope = try JSONDecoder().decode(WireEnvelope.self, from: data)
        } catch {
            logger.warning("Failed to decode agy usage JSON payload (error type: \(String(describing: type(of: error)), privacy: .public))")
            return AgyUsageParseResult(
                snapshots: [
                    UsageSnapshot.unknown(
                        provider: .agy,
                        reason: AgyUsageReason.invalidJSON,
                        updatedAt: updatedAt
                    ),
                ]
            )
        }

        if let status = envelope.status?.trimmingCharacters(in: .whitespacesAndNewlines),
           !status.isEmpty,
           status.caseInsensitiveCompare("SUCCESS") != .orderedSame {
            return AgyUsageParseResult(
                snapshots: [
                    UsageSnapshot.unknown(
                        provider: .agy,
                        reason: AgyUsageReason.commandStatusNotSuccess,
                        updatedAt: updatedAt
                    ),
                ]
            )
        }

        guard let groups = envelope.command?.data?.groups, !groups.isEmpty else {
            return AgyUsageParseResult(
                snapshots: [
                    UsageSnapshot.unknown(
                        provider: .agy,
                        reason: AgyUsageReason.noQuotaData,
                        updatedAt: updatedAt
                    ),
                ]
            )
        }

        var accumulators: [String: GroupAccumulator] = [:]
        var ignoredBucketIDs: [String] = []

        for group in groups {
            guard let buckets = group.buckets else { continue }
            for bucket in buckets {
                let rawID = bucket.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                guard let known = KnownBucket(rawValue: rawID) else {
                    if !rawID.isEmpty {
                        ignoredBucketIDs.append(rawID)
                    } else {
                        ignoredBucketIDs.append("<missing-id>")
                    }
                    logger.info("Ignoring unknown agy usage bucket id")
                    continue
                }

                if let rawWindow = bucket.window?.trimmingCharacters(in: .whitespacesAndNewlines),
                   !rawWindow.isEmpty,
                   rawWindow.caseInsensitiveCompare(known.expectedWindow) != .orderedSame {
                    ignoredBucketIDs.append(rawID)
                    logger.info("Ignoring agy usage bucket with mismatched window")
                    continue
                }

                guard let remaining = bucket.remainingFraction,
                      let usedPercent = UsagePercent.fromRemainingFraction(remaining) else {
                    ignoredBucketIDs.append(rawID)
                    logger.info("Ignoring agy usage bucket with missing or invalid remaining_fraction")
                    continue
                }

                let resetsAt = parseISO8601Date(bucket.resetTime)
                let quotaWindow = QuotaWindow(usedPercent: usedPercent, resetsAt: resetsAt)

                var acc = accumulators[known.modelGroup] ?? GroupAccumulator()
                if known.isFiveHour {
                    acc.fiveHour = quotaWindow
                } else {
                    acc.weekly = quotaWindow
                }
                accumulators[known.modelGroup] = acc
            }
        }

        let orderedGroups = [AgyModelGroup.gemini, AgyModelGroup.claudeGPT]
        var snapshots: [UsageSnapshot] = []
        for groupName in orderedGroups {
            guard let acc = accumulators[groupName], acc.hasAnyWindow else { continue }
            snapshots.append(
                UsageSnapshot(
                    provider: .agy,
                    modelGroup: groupName,
                    fiveHour: acc.fiveHour,
                    weekly: acc.weekly,
                    todayTokens: nil,
                    sessionTokens: [:],
                    updatedAt: updatedAt,
                    quotaStatus: .ok,
                    tokenStatus: .unavailable(reason: AgyUsageReason.tokensNotSupported)
                )
            )
        }

        if snapshots.isEmpty {
            return AgyUsageParseResult(
                snapshots: [
                    UsageSnapshot.unknown(
                        provider: .agy,
                        reason: AgyUsageReason.noQuotaData,
                        updatedAt: updatedAt
                    ),
                ],
                ignoredBucketIDs: ignoredBucketIDs
            )
        }

        return AgyUsageParseResult(snapshots: snapshots, ignoredBucketIDs: ignoredBucketIDs)
    }

    private static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else {
            return nil
        }

        let fractionalFormatter = ISO8601DateFormatter()
        fractionalFormatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = fractionalFormatter.date(from: trimmed) {
            return date
        }

        let standardFormatter = ISO8601DateFormatter()
        standardFormatter.formatOptions = [.withInternetDateTime]
        return standardFormatter.date(from: trimmed)
    }
}
