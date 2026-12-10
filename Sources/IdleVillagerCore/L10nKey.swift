/// Every key in `Localizable.strings`. Both `en.lproj` and `zh-Hant.lproj` must define exactly these keys
/// with the same `{name}` placeholders (checked by `LocalizationTests`).
///
/// Count-dependent texts use a `.one` / `.other` key pair, picked by `LocalizedStrings.countText`.
public enum L10nKey: String, CaseIterable, Hashable, Sendable {
    // MARK: Normalized state short texts
    case stateWorking = "state.working"
    case stateNeedsApproval = "state.needsApproval"
    case stateDone = "state.done"
    case stateIdle = "state.idle"
    case stateError = "state.error"
    case stateUnknown = "state.unknown"

    // MARK: Separators
    /// Joins items of a list, e.g. the states in a conflict note.
    case listSeparator = "separator.list"
    /// Joins the clauses of an accessibility description.
    case clauseSeparator = "separator.clause"

    // MARK: Session list and stale data
    case staleSuffix = "row.staleSuffix"
    case conflictNote = "row.conflictNote"
    case agentCountOne = "count.agents.one"
    case agentCountOther = "count.agents.other"
    case emptyConnected = "empty.connected"
    case emptyDisconnected = "empty.disconnected"

    // MARK: Connection
    case connectionConnected = "connection.connected"
    case connectionNotConnected = "connection.notConnected"
    case connectionDisconnected = "connection.disconnected"
    case connectionReconnecting = "connection.reconnecting"

    // MARK: Footer
    case footerSource = "footer.source"
    case footerNeverUpdated = "footer.neverUpdated"
    case footerLastUpdated = "footer.lastUpdated"
    case footerStaleNotice = "footer.staleNotice"
    case footerQuit = "footer.quit"
    case footerSettings = "footer.settings"
    case timeJustNow = "time.justNow"
    case timeSecondsAgoOne = "time.secondsAgo.one"
    case timeSecondsAgoOther = "time.secondsAgo.other"
    case timeMinutesAgoOne = "time.minutesAgo.one"
    case timeMinutesAgoOther = "time.minutesAgo.other"
    case timeHoursAgoOne = "time.hoursAgo.one"
    case timeHoursAgoOther = "time.hoursAgo.other"
    case timeDaysAgoOne = "time.daysAgo.one"
    case timeDaysAgoOther = "time.daysAgo.other"

    // MARK: Menu bar
    case menuBarDisconnected = "menuBar.disconnected"
    case menuBarZeroAgents = "menuBar.zeroAgents"
    case menuBarNoAgentsAccessibility = "menuBar.accessibility.noAgents"
    case menuBarStateCountAccessibility = "menuBar.accessibility.stateCount"
    case menuBarHiddenWithDoneShownAccessibility = "menuBar.accessibility.hiddenErrorUnknown"
    case menuBarHiddenAccessibility = "menuBar.accessibility.hiddenDoneErrorUnknown"
    case menuBarCharacterAccessibility = "menuBar.accessibility.character"

    // MARK: Popover
    case dismissFocusFailure = "popover.dismissFailure"
    case tabAccessibilityOne = "popover.tab.accessibility.one"
    case tabAccessibilityOther = "popover.tab.accessibility.other"
    case tabCollapsed = "popover.tab.collapsed"
    case tabExpanded = "popover.tab.expanded"
    case tabToggleHint = "popover.tab.toggleHint"
    case rowFocusHint = "popover.row.focusHint"

    // MARK: Focus failures
    case focusTargetNotFound = "focus.targetNotFound"
    case focusUnsupported = "focus.unsupported"
    case focusDisconnected = "focus.disconnected"
    case focusWindowNotBroughtToFront = "focus.windowNotBroughtToFront"
    case focusDemoMode = "focus.demoMode"
    case focusBanner = "focus.banner"

    // MARK: Source and version
    case sourceDemo = "source.demo"
    case versionDevelopment = "version.development"
    case versionDevelopmentAccessibility = "version.accessibility.development"
    case versionReleaseAccessibility = "version.accessibility.release"

    // MARK: Demo data
    case demoTabAPI = "demo.tab.api"
    case demoTabTests = "demo.tab.tests"
    case demoTabUI = "demo.tab.ui"
    case demoWaitingReason = "demo.waitingReason"

    // MARK: Settings
    case settingsMenuBarSection = "settings.menuBar.section"
    case settingsMenuBarMode = "settings.menuBar.mode"
    case settingsModeCounts = "settings.menuBar.mode.counts"
    case settingsModeFewCharacters = "settings.menuBar.mode.fewCharacters"
    case settingsAlwaysShowZeroCounts = "settings.menuBar.alwaysShowZeroCounts"
    case settingsShowDoneCount = "settings.menuBar.showDoneCount"
    case settingsPreviewHeader = "settings.preview.header"
    case settingsPreviewFooter = "settings.preview.footer"
    case settingsBehaviorSection = "settings.behavior.section"
    case settingsSortRule = "settings.behavior.sortRule"
    case settingsSortPriority = "settings.behavior.sortRule.priority"
    case settingsSortWorkspaceName = "settings.behavior.sortRule.workspaceName"
    case settingsSortFixed = "settings.behavior.sortRule.fixed"
    case settingsAnimations = "settings.behavior.animations"
    case settingsLowDistractionAlerts = "settings.behavior.lowDistractionAlerts"
    case settingsLowDistractionAlertsDetail = "settings.behavior.lowDistractionAlerts.detail"
    case settingsLanguage = "settings.appearance.language"
    case settingsAppearanceSection = "settings.appearance.section"
    case settingsTranslucentPopover = "settings.appearance.translucentPopover"
    case settingsTranslucentPopoverDetail = "settings.appearance.translucentPopover.detail"
    case settingsTranslucentPopoverReduced = "settings.appearance.translucentPopover.reducedBySystem"

    // MARK: Usage
    case usageSectionTitle = "usage.section.title"
    case usageWindowFiveHour = "usage.window.fiveHour"
    case usageWindowWeekly = "usage.window.weekly"
    case usageQuotaUnknown = "usage.quotaUnknown"
    case usageQuotaUnknownWithReason = "usage.quotaUnknown.withReason"
    case usageUnknown = "usage.unknown"
    case usageUnknownWithReason = "usage.unknown.withReason"
    case usageModelGroupGemini = "usage.modelGroup.gemini"
    case usageModelGroupClaudeGPT = "usage.modelGroup.claudeGPT"
    case usageReasonNoDataReturned = "usage.reason.noDataReturned"
    case usageClaudeMissingQuota = "usage.claude.missingQuota"
    case usageClaudeProjectsDirNotFound = "usage.claude.projectsDirNotFound"
    case usageAgyNotLoggedIn = "usage.agy.notLoggedIn"
    case usageAgyAPIKeyModeUnsupported = "usage.agy.apiKeyModeUnsupported"
    case usageAgyExecutableNotFound = "usage.agy.executableNotFound"
    case usageAgyTimedOut = "usage.agy.timedOut"
    case usageAgyLaunchFailed = "usage.agy.launchFailed"
    case usageAgyInvalidJSON = "usage.agy.invalidJSON"
    case usageAgyCommandStatusNotSuccess = "usage.agy.commandStatusNotSuccess"
    case usageAgyNoQuotaData = "usage.agy.noQuotaData"
    case usageAgyNonZeroExit = "usage.agy.nonZeroExit"
    case usageAgyTokensNotSupported = "usage.agy.tokensNotSupported"
    case usageCodexNoSessionLogs = "usage.codex.noSessionLogs"
    case usageCodexNoTokenCountEvents = "usage.codex.noTokenCountEvents"
    case usageCodexQuotaNotIntegrated = "usage.codex.quotaNotIntegrated"
    case usageResetFiveHour = "usage.reset.fiveHour"
    case usageResetFiveHourSoon = "usage.reset.fiveHour.soon"
    case usageResetWeekly = "usage.reset.weekly"
    case usageResetWeeklySoon = "usage.reset.weekly.soon"
    case usageTodayTokens = "usage.todayTokens"
    case usageEmptyNoData = "usage.empty.noData"
    case usageEmptyAllDisabled = "usage.empty.allDisabled"
    case usageDurationLessThanMinute = "usage.duration.lessThanMinute"
    case usageDurationMinutesOne = "usage.duration.minutes.one"
    case usageDurationMinutesOther = "usage.duration.minutes.other"
    case usageDurationHoursOne = "usage.duration.hours.one"
    case usageDurationHoursOther = "usage.duration.hours.other"
    case usageDurationHoursMinutes = "usage.duration.hoursMinutes"
    case usageDurationDaysOne = "usage.duration.days.one"
    case usageDurationDaysOther = "usage.duration.days.other"
    case usageDurationDaysHours = "usage.duration.daysHours"
    case menuBarUsageAccessibility = "menuBar.accessibility.usage"
    case menuBarUsageWithResetAccessibility = "menuBar.accessibility.usageWithReset"
    case menuBarUsageResetSoonAccessibility = "menuBar.accessibility.usageResetSoon"

    // MARK: Usage Settings
    case settingsUsageSection = "settings.usage.section"
    case settingsUsageEnabled = "settings.usage.enabled"
    case settingsUsageMenuBarSummary = "settings.usage.menuBarSummary"
    case settingsUsageMenuBarSummaryDetail = "settings.usage.menuBarSummary.detail"
    case settingsUsageProvidersHeader = "settings.usage.providers.header"
    case settingsUsagePollingInterval = "settings.usage.pollingInterval"
    case settingsUsagePollingIntervalMinutesOne = "settings.usage.pollingInterval.minutes.one"
    case settingsUsagePollingIntervalMinutesOther = "settings.usage.pollingInterval.minutes.other"
}
