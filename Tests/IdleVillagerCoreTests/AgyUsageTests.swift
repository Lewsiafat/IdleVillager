import Foundation
import Testing
import IdleVillagerCore

private let agyBaseNow = Date(timeIntervalSince1970: 1_800_000_000)

private struct FakeAgyCommandRunner: AgyCommandRunner {
    let outcome: AgyCommandOutcome

    func runUsageJSON(timeout: TimeInterval) async -> AgyCommandOutcome {
        outcome
    }
}

private func loadAgyFixtureData() throws -> Data {
    let url = try #require(
        Bundle.module.url(forResource: "agy-usage-sample", withExtension: "json", subdirectory: "Fixtures")
    )
    return try Data(contentsOf: url)
}

struct AgyUsageParserTests {
    @Test func parsesBothGroupsFromSampleFixtureAndConvertsRemainingToUsed() throws {
        let data = try loadAgyFixtureData()
        let result = AgyUsageParser.parse(data: data, updatedAt: agyBaseNow)

        #expect(result.ignoredBucketIDs.isEmpty)
        #expect(result.snapshots.count == 2)

        let gemini = result.snapshots[0]
        #expect(gemini.provider == .agy)
        #expect(gemini.modelGroup == AgyModelGroup.gemini)
        #expect(gemini.quotaStatus == .ok)
        #expect(gemini.tokenStatus == .unavailable(reason: AgyUsageReason.tokensNotSupported))
        #expect(gemini.updatedAt == agyBaseNow)
        #expect(gemini.todayTokens == nil)
        #expect(gemini.sessionTokens.isEmpty)

        let geminiWeekly = try #require(gemini.weekly)
        #expect(geminiWeekly.usedPercent.rounded == 15)
        #expect(geminiWeekly.hasResetInfo == true)
        #expect(geminiWeekly.resetsAt == ISO8601DateFormatter().date(from: "2026-12-14T08:00:54Z"))

        let geminiFiveHour = try #require(gemini.fiveHour)
        #expect(geminiFiveHour.usedPercent.rounded == 8)
        #expect(geminiFiveHour.hasResetInfo == true)
        #expect(geminiFiveHour.resetsAt == ISO8601DateFormatter().date(from: "2026-12-10T07:13:13Z"))

        let thirdParty = result.snapshots[1]
        #expect(thirdParty.provider == .agy)
        #expect(thirdParty.modelGroup == AgyModelGroup.claudeGPT)
        #expect(thirdParty.quotaStatus == .ok)
        #expect(thirdParty.tokenStatus == .unavailable(reason: AgyUsageReason.tokensNotSupported))

        let thirdPartyWeekly = try #require(thirdParty.weekly)
        #expect(thirdPartyWeekly.usedPercent.rounded == 0)
        #expect(thirdPartyWeekly.hasResetInfo == false)
        #expect(thirdPartyWeekly.resetsAt == nil)

        let thirdPartyFiveHour = try #require(thirdParty.fiveHour)
        #expect(thirdPartyFiveHour.usedPercent.rounded == 0)
        #expect(thirdPartyFiveHour.hasResetInfo == false)
        #expect(thirdPartyFiveHour.resetsAt == nil)
    }

    @Test func parsesWhenOnlyOneGroupIsPresent() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Gemini Models",
                  "buckets": [
                    {
                      "id": "gemini-5h",
                      "window": "5h",
                      "remaining_fraction": 0.4,
                      "reset_time": "2026-12-10T07:13:13.500Z"
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let result = AgyUsageParser.parse(data: Data(json.utf8), updatedAt: agyBaseNow)
        #expect(result.ignoredBucketIDs.isEmpty)
        #expect(result.snapshots.count == 1)

        let gemini = result.snapshots[0]
        #expect(gemini.modelGroup == AgyModelGroup.gemini)
        #expect(gemini.quotaStatus == .ok)
        #expect(gemini.tokenStatus == .unavailable(reason: AgyUsageReason.tokensNotSupported))
        #expect(try #require(gemini.fiveHour).usedPercent.rounded == 60)
        #expect(gemini.fiveHour?.resetsAt != nil)
        #expect(gemini.weekly == nil)
    }

    @Test func ignoresUnknownBucketIDsAndMismatchedWindowsWithoutGuessing() throws {
        let json = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Mixed",
                  "buckets": [
                    {
                      "id": "future-model-daily",
                      "window": "daily",
                      "remaining_fraction": 0.5
                    },
                    {
                      "id": "gemini-5h",
                      "window": "weekly",
                      "remaining_fraction": 0.5
                    },
                    {
                      "id": "3p-weekly",
                      "window": "weekly",
                      "remaining_fraction": 0.75,
                      "reset_time": "not-a-valid-date"
                    }
                  ]
                }
              ]
            }
          }
        }
        """

        let result = AgyUsageParser.parse(data: Data(json.utf8), updatedAt: agyBaseNow)
        #expect(result.ignoredBucketIDs == ["future-model-daily", "gemini-5h"])
        #expect(result.snapshots.count == 1)

        let snapshot = result.snapshots[0]
        #expect(snapshot.modelGroup == AgyModelGroup.claudeGPT)
        #expect(snapshot.quotaStatus == .ok)
        #expect(snapshot.tokenStatus == .unavailable(reason: AgyUsageReason.tokensNotSupported))
        #expect(snapshot.fiveHour == nil)
        #expect(try #require(snapshot.weekly).usedPercent.rounded == 25)
        #expect(snapshot.weekly?.resetsAt == nil)
    }

    @Test func returnsUnknownWhenAllBucketsAreUnknownOrGroupsEmpty() {
        let onlyUnknownJSON = """
        {
          "status": "SUCCESS",
          "command": {
            "name": "usage",
            "data": {
              "groups": [
                {
                  "name": "Future Models",
                  "buckets": [
                    { "id": "unknown-bucket", "window": "5h", "remaining_fraction": 0.2 }
                  ]
                }
              ]
            }
          }
        }
        """

        let unknownResult = AgyUsageParser.parse(data: Data(onlyUnknownJSON.utf8), updatedAt: agyBaseNow)
        #expect(unknownResult.ignoredBucketIDs == ["unknown-bucket"])
        #expect(unknownResult.snapshots.count == 1)
        #expect(unknownResult.snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.noQuotaData))
        #expect(unknownResult.snapshots[0].tokenStatus == .unknown(reason: AgyUsageReason.noQuotaData))
        #expect(unknownResult.snapshots[0].fiveHour == nil)
        #expect(unknownResult.snapshots[0].weekly == nil)

        let emptyGroupsJSON = #"{"status":"SUCCESS","command":{"name":"usage","data":{"groups":[]}}}"#
        let emptyResult = AgyUsageParser.parse(data: Data(emptyGroupsJSON.utf8), updatedAt: agyBaseNow)
        #expect(emptyResult.snapshots.count == 1)
        #expect(emptyResult.snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.noQuotaData))
    }

    @Test func returnsUnknownWhenTopLevelStatusIsNotSuccess() {
        let json = #"{"status":"ERROR","command":{"name":"usage","data":{"groups":[]}}}"#
        let result = AgyUsageParser.parse(data: Data(json.utf8), updatedAt: agyBaseNow)
        #expect(result.snapshots.count == 1)
        #expect(result.snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.commandStatusNotSuccess))
    }

    @Test func returnsUnknownOnInvalidOrEmptyJSONWithoutLeakingRawContent() {
        let sensitiveRaw = "SECRET_PROMPT_DO_NOT_LEAK {not-valid-json"
        let invalidResult = AgyUsageParser.parse(data: Data(sensitiveRaw.utf8), updatedAt: agyBaseNow)
        #expect(invalidResult.snapshots.count == 1)
        #expect(invalidResult.snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.invalidJSON))
        #expect(invalidResult.snapshots[0].quotaStatus.reason?.contains("SECRET_PROMPT") == false)

        let emptyResult = AgyUsageParser.parse(data: Data(), updatedAt: agyBaseNow)
        #expect(emptyResult.snapshots.count == 1)
        #expect(emptyResult.snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.invalidJSON))
    }
}

struct AgyExecutableLocatorTests {
    @Test func prefersPathEntryBeforeCommonFallbackLocations() {
        let existing: Set<String> = [
            "/custom/bin/agy",
            "/Users/tester/.local/bin/agy",
        ]
        let resolved = AgyExecutableLocator.resolve(
            environment: ["PATH": "/usr/bin:/custom/bin"],
            homeDirectory: "/Users/tester",
            isExecutable: { existing.contains($0) }
        )
        #expect(resolved == "/custom/bin/agy")
    }

    @Test func fallsBackToCommonLocationsWhenNotInPath() {
        let existing: Set<String> = ["/Users/tester/.local/bin/agy"]
        let resolved = AgyExecutableLocator.resolve(
            environment: ["PATH": "/usr/bin:/bin"],
            homeDirectory: "/Users/tester",
            isExecutable: { existing.contains($0) }
        )
        #expect(resolved == "/Users/tester/.local/bin/agy")
    }

    @Test func expandsTildeInPathEntries() {
        let existing: Set<String> = ["/Users/tester/tools/agy"]
        let resolved = AgyExecutableLocator.resolve(
            environment: ["PATH": "~/tools:/usr/bin"],
            homeDirectory: "/Users/tester",
            isExecutable: { existing.contains($0) }
        )
        #expect(resolved == "/Users/tester/tools/agy")
    }

    @Test func returnsNilWhenExecutableIsMissingEverywhere() {
        let resolved = AgyExecutableLocator.resolve(
            environment: ["PATH": "/usr/bin:/bin"],
            homeDirectory: "/Users/tester",
            isExecutable: { _ in false }
        )
        #expect(resolved == nil)
    }
}

struct AgyUsageProviderTests {
    @Test func fetchesAndAggregatesValidFixtureSnapshots() async throws {
        let data = try loadAgyFixtureData()
        let provider = AgyUsageProvider(
            runner: FakeAgyCommandRunner(outcome: .exited(exitCode: 0, stdout: data, stderr: Data())),
            now: { agyBaseNow }
        )

        let snapshots = try await provider.fetchUsage()
        #expect(snapshots.count == 2)

        let aggregated = await UsageAggregator.collect(
            from: [provider],
            enabledProviders: [.agy],
            at: agyBaseNow
        )
        #expect(aggregated.entries.count == 2)
        #expect(aggregated.hasAnyAvailableUsage == true)
        #expect(aggregated.mostUrgentFiveHour?.snapshot.modelGroup == AgyModelGroup.gemini)
        #expect(aggregated.mostUrgentFiveHour?.snapshot.fiveHour?.usedPercent.rounded == 8)
    }

    @Test func mapsNotLoggedInErrorToUnknownWithoutLeakingRawStderr() async throws {
        let stderr = "Error: Please sign in to view account usage. Launch the CLI without arguments to sign in.\n"
        let provider = AgyUsageProvider(
            runner: FakeAgyCommandRunner(
                outcome: .exited(exitCode: 1, stdout: Data(), stderr: Data(stderr.utf8))
            ),
            now: { agyBaseNow }
        )

        let snapshots = try await provider.fetchUsage()
        #expect(snapshots.count == 1)
        #expect(snapshots[0].provider == .agy)
        #expect(snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.notLoggedIn))
        #expect(snapshots[0].tokenStatus == .unknown(reason: AgyUsageReason.notLoggedIn))
        #expect(snapshots[0].fiveHour == nil)
        #expect(snapshots[0].weekly == nil)
        #expect(snapshots[0].quotaStatus.reason?.contains("Launch the CLI") == false)
    }

    @Test func mapsAPIKeyModeErrorToUnavailableWithoutLeakingCredentials() async throws {
        let stderr = "Error: Usage is not available in API key authentication mode (key=sk-fake-secret)\n"
        let provider = AgyUsageProvider(
            runner: FakeAgyCommandRunner(
                outcome: .exited(exitCode: 1, stdout: Data(), stderr: Data(stderr.utf8))
            ),
            now: { agyBaseNow }
        )

        let snapshots = try await provider.fetchUsage()
        #expect(snapshots.count == 1)
        #expect(snapshots[0].quotaStatus == .unavailable(reason: AgyUsageReason.apiKeyModeUnsupported))
        #expect(snapshots[0].tokenStatus == .unavailable(reason: AgyUsageReason.apiKeyModeUnsupported))
        #expect(snapshots[0].fiveHour == nil)
        #expect(snapshots[0].weekly == nil)
        #expect(snapshots[0].quotaStatus.reason?.contains("sk-fake-secret") == false)
    }

    @Test func mapsExecutableNotFoundTimeoutLaunchFailureAndGenericNonZeroExit() async throws {
        let cases: [(AgyCommandOutcome, UsageStatus)] = [
            (
                .executableNotFound,
                .unavailable(reason: AgyUsageReason.executableNotFound)
            ),
            (
                .timedOut,
                .unavailable(reason: AgyUsageReason.timedOut)
            ),
            (
                .launchFailed,
                .unavailable(reason: AgyUsageReason.launchFailed)
            ),
            (
                .exited(exitCode: 2, stdout: Data(), stderr: Data("unexpected internal error: token=abc123".utf8)),
                .unavailable(reason: AgyUsageReason.nonZeroExit(code: 2))
            ),
        ]

        for (outcome, expectedStatus) in cases {
            let provider = AgyUsageProvider(
                runner: FakeAgyCommandRunner(outcome: outcome),
                now: { agyBaseNow }
            )
            let snapshots = try await provider.fetchUsage()
            #expect(snapshots.count == 1)
            #expect(snapshots[0].provider == .agy)
            #expect(snapshots[0].quotaStatus == expectedStatus)
            #expect(snapshots[0].tokenStatus == expectedStatus)
            #expect(snapshots[0].fiveHour == nil)
            #expect(snapshots[0].weekly == nil)
            #expect(snapshots[0].quotaStatus.reason?.contains("abc123") == false)
        }
    }

    @Test func mapsZeroExitWithMalformedJSONToUnknown() async throws {
        let provider = AgyUsageProvider(
            runner: FakeAgyCommandRunner(
                outcome: .exited(exitCode: 0, stdout: Data("{broken".utf8), stderr: Data())
            ),
            now: { agyBaseNow }
        )

        let snapshots = try await provider.fetchUsage()
        #expect(snapshots.count == 1)
        #expect(snapshots[0].quotaStatus == .unknown(reason: AgyUsageReason.invalidJSON))
        #expect(snapshots[0].tokenStatus == .unknown(reason: AgyUsageReason.invalidJSON))
        #expect(snapshots[0].fiveHour == nil)
        #expect(snapshots[0].weekly == nil)
    }
}
