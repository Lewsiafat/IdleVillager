import SwiftUI
import IdleVillagerCore

/// 設定視窗中的「用量」區段：總開關、選單列摘要開關、各來源開關與輪詢更新間隔（1–15 分鐘）。
struct UsageSettingsSection: View {
    @Bindable var settings: AppSettings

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
        }
    }
}
