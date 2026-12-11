import AppKit
import SwiftUI
import IdleVillagerCore

/// 設定視窗的分頁識別：一般、用量、外觀。
private enum SettingsTab: Hashable {
    case general
    case usage
    case appearance
}

/// 設定視窗內容，採 macOS 標準上方分頁（一般、用量、外觀），各分頁使用分組表單樣式。
struct SettingsView: View {
    @Bindable var settings: AppSettings
    let statusLineManager: ClaudeStatusLineManager
    @State private var selectedTab: SettingsTab = .general

    var body: some View {
        TabView(selection: $selectedTab) {
            generalTab
                .tabItem {
                    Label(L10n.text(.settingsTabGeneral), systemImage: "gearshape")
                }
                .tag(SettingsTab.general)

            usageTab
                .tabItem {
                    Label(L10n.text(.settingsTabUsage), systemImage: "chart.bar")
                }
                .tag(SettingsTab.usage)

            appearanceTab
                .tabItem {
                    Label(L10n.text(.settingsTabAppearance), systemImage: "paintbrush")
                }
                .tag(SettingsTab.appearance)
        }
        // 介面語言改變時重建整個分頁與表單，分頁名稱、所有標題與說明才會換成新語言。
        // selectedTab 存在 SettingsView 的 State，重建 TabView 時會維持目前分頁。
        .id(settings.language)
    }

    private var generalTab: some View {
        Form {
            MenuBarPreviewSection(settings: settings)
            Section(L10n.text(.settingsMenuBarSection)) {
                Picker(L10n.text(.settingsMenuBarMode), selection: $settings.menuBarMode) {
                    Text(L10n.text(.settingsModeCounts)).tag(MenuBarMode.counts)
                    Text(L10n.text(.settingsModeFewCharacters)).tag(MenuBarMode.fewCharacters)
                }
                Toggle(L10n.text(.settingsAlwaysShowZeroCounts), isOn: $settings.alwaysShowZeroCounts)
                Toggle(L10n.text(.settingsShowDoneCount), isOn: $settings.showDoneCount)
            }
            BehaviorSettingsSection(settings: settings)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var usageTab: some View {
        Form {
            UsageSettingsSection(settings: settings, statusLineManager: statusLineManager)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }

    private var appearanceTab: some View {
        Form {
            AppearanceSettingsSection(settings: settings)
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
    }
}

/// 設定視窗頂部的「選單列預覽」：以示範資料依目前設定即時畫出選單列 label。
///
/// 直接重用 `MenuBarLabel`，排版與狀態判定都不在這裡重寫；示範快照由 `StoreSnapshot.menuBarPreview(for:)` 依模式挑選，
/// 讓少量角色模式的預覽確實畫出角色，而不是因 Session 數量達到門檻退回數量模式。
private struct MenuBarPreviewSection: View {
    let settings: AppSettings

    var body: some View {
        Section {
            HStack {
                Spacer()
                MenuBarLabel(
                    snapshot: .menuBarPreview(for: settings.menuBarMode),
                    usageSnapshot: .menuBarPreview(),
                    settings: settings
                )
                    .frame(height: 22)
                    .padding(.horizontal, 10)
                    .background(.bar, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(.separator))
                Spacer()
            }
            .padding(.vertical, 4)
        } header: {
            Text(L10n.text(.settingsPreviewHeader))
        } footer: {
            Text(L10n.text(.settingsPreviewFooter))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}

/// Popover footer 的設定入口，與「結束 IdleVillager」並排。App 只出現在選單列，沒有應用程式選單，因此開啟設定前先把 App 帶到前景。
struct SettingsEntryButton: View {
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(L10n.text(.footerSettings)) {
            NSApplication.shared.activate()
            openSettings()
        }
        .keyboardShortcut(",", modifiers: .command)
    }
}
