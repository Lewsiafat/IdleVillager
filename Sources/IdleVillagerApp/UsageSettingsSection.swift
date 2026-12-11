import SwiftUI
import IdleVillagerCore

/// 設定視窗中的「用量」區段：總開關、選單列摘要開關、各來源開關、輪詢更新間隔（1–15 分鐘）
/// 與 Claude Code statusline 包裝腳本的啟用／還原控制。
struct UsageSettingsSection: View {
    @Bindable var settings: AppSettings
    let statusLineManager: ClaudeStatusLineManager

    @State private var statusLineStatus: ClaudeStatusLineStatus?
    @State private var statusLineError: String?
    @State private var statusLineNotice: String?

    var body: some View {
        Section(L10n.text(.settingsUsageSection)) {
            Toggle(L10n.text(.settingsUsageEnabled), isOn: $settings.usageEnabled)

            Toggle(isOn: $settings.showMenuBarUsageSummary) {
                Text(L10n.text(.settingsUsageMenuBarSummary))
                Text(L10n.text(.settingsUsageMenuBarSummaryDetail))
                    .font(.caption)
            }
            .disabled(!settings.usageEnabled)

            Picker(L10n.text(.settingsUsagePollingInterval), selection: $settings.usagePollingIntervalMinutes) {
                ForEach(
                    AppSettings.minUsagePollingIntervalMinutes...AppSettings.maxUsagePollingIntervalMinutes,
                    id: \.self
                ) { minutes in
                    Text(L10n.countText(
                        one: .settingsUsagePollingIntervalMinutesOne,
                        other: .settingsUsagePollingIntervalMinutesOther,
                        count: minutes
                    ))
                    .tag(minutes)
                }
            }
            .disabled(!settings.usageEnabled)

            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.text(.settingsUsageProvidersHeader))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Toggle(UsageFormatting.providerDisplayName(.claude), isOn: $settings.usageClaudeEnabled)
                Toggle(UsageFormatting.providerDisplayName(.agy), isOn: $settings.usageAgyEnabled)
                Toggle(UsageFormatting.providerDisplayName(.codex), isOn: $settings.usageCodexEnabled)
            }
            .disabled(!settings.usageEnabled)

            claudeStatusLineControls
                .disabled(!settings.usageEnabled || !settings.usageClaudeEnabled)
        }
        .task {
            statusLineStatus = await statusLineManager.status()
            for await updatedStatus in await statusLineManager.statusChanges() {
                guard !Task.isCancelled else { break }
                statusLineStatus = updatedStatus
            }
        }
    }

    private var claudeStatusLineControls: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(L10n.text(.settingsClaudeStatusLineTitle))
                Spacer()
                statusBadge
            }

            statusLineDetailView

            if let statusLineNotice {
                Text(statusLineNotice)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let statusLineError {
                Text(statusLineError)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let statusLineStatus {
                HStack(spacing: 8) {
                    switch statusLineStatus.state {
                    case .notEnabled:
                        Button(L10n.text(.settingsClaudeStatusLineEnableButton)) {
                            enableStatusLine()
                        }
                    case .enabled:
                        Button(L10n.text(.settingsClaudeStatusLineRestoreButton)) {
                            restoreStatusLine()
                        }
                    case .wrapperMissing:
                        Button(L10n.text(.settingsClaudeStatusLineEnableButton)) {
                            enableStatusLine()
                        }
                        Button(L10n.text(.settingsClaudeStatusLineRestoreButton)) {
                            restoreStatusLine()
                        }
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var statusBadge: some View {
        if let statusLineStatus {
            switch statusLineStatus.state {
            case .enabled:
                Label(L10n.text(.settingsClaudeStatusLineStatusEnabled), systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.green)
            case .notEnabled:
                Text(L10n.text(.settingsClaudeStatusLineStatusNotEnabled))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            case .wrapperMissing:
                Label(L10n.text(.settingsClaudeStatusLineStatusWrapperMissing), systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
    }

    @ViewBuilder
    private var statusLineDetailView: some View {
        if let statusLineStatus {
            switch statusLineStatus.state {
            case .notEnabled(let existingCommand):
                Text(L10n.text(.settingsClaudeStatusLineExplanation))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let existingCommand {
                    Text(L10n.text(.settingsClaudeStatusLineCurrentCommand, ["command": existingCommand]))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
            case .enabled:
                if let originalCommand = statusLineStatus.originalCommand {
                    Text(L10n.text(.settingsClaudeStatusLineForwardedCommand, ["command": originalCommand]))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                } else {
                    Text(L10n.text(.settingsClaudeStatusLineNoOriginalCommand))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            case .wrapperMissing:
                Text(L10n.text(.settingsClaudeStatusLineWrapperMissingDetail))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func enableStatusLine() {
        Task {
            do {
                statusLineError = nil
                statusLineNotice = nil
                statusLineStatus = try await statusLineManager.enable()
                settings.hasPromptedClaudeStatusLine = true
            } catch {
                statusLineError = error.localizedDescription
            }
        }
    }

    private func restoreStatusLine() {
        Task {
            do {
                statusLineError = nil
                statusLineNotice = nil
                let result = try await statusLineManager.restore()
                statusLineStatus = result.status
                if result.outcome == .skippedSettingsModified {
                    statusLineNotice = L10n.text(.settingsClaudeStatusLineRestoreSkipped)
                }
            } catch {
                statusLineError = error.localizedDescription
            }
        }
    }
}
