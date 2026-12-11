import AppKit
import SwiftUI
import IdleVillagerCore

/// 首次啟動時顯示一次的 Claude Code statusline 同意視窗控制器。
///
/// 不在安裝時修改 `~/.claude/settings.json`，改由這裡向使用者清楚說明會改什麼，
/// 經使用者按「同意並啟用」後才備份並更新 `statusLine.command`。
@MainActor
final class ClaudeStatusLineConsentWindowController: NSObject, NSWindowDelegate {
    static let shared = ClaudeStatusLineConsentWindowController()

    private var window: NSWindow?
    private var settings: AppSettings?

    func presentIfNeeded(
        settings: AppSettings,
        manager: ClaudeStatusLineManager
    ) async {
        guard !settings.hasPromptedClaudeStatusLine else { return }
        let status = await manager.status()
        guard status.claudeDirectoryExists, !status.isEnabled else { return }
        guard window == nil else { return }

        self.settings = settings
        let contentView = ClaudeStatusLineConsentView(
            status: status,
            onEnable: { [weak self] in
                try await manager.enable()
                settings.hasPromptedClaudeStatusLine = true
                self?.closeWindow()
            },
            onLater: { [weak self] in
                settings.hasPromptedClaudeStatusLine = true
                self?.closeWindow()
            }
        )

        let hosting = NSHostingController(rootView: contentView)
        let window = NSWindow(contentViewController: hosting)
        window.title = L10n.text(.claudeStatusLineConsentWindowTitle)
        window.styleMask = [.titled, .closable]
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        self.window = window

        NSApplication.shared.activate()
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        settings?.hasPromptedClaudeStatusLine = true
        window = nil
        settings = nil
    }

    private func closeWindow() {
        window?.close()
        window = nil
        settings = nil
    }
}

private struct ClaudeStatusLineConsentView: View {
    let status: ClaudeStatusLineStatus
    let onEnable: @MainActor () async throws -> Void
    let onLater: () -> Void

    @State private var errorMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Image(systemName: "chart.bar.doc.horizontal")
                    .font(.title2)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(L10n.text(.claudeStatusLineConsentHeading))
                    .font(.headline)
            }

            Text(L10n.text(.settingsClaudeStatusLineExplanation))
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if case .notEnabled(let existingCommand) = status.state, let existingCommand {
                Text(L10n.text(.settingsClaudeStatusLineCurrentCommand, ["command": existingCommand]))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
            }

            Text(L10n.text(.claudeStatusLineConsentSettingsHint))
                .font(.caption)
                .foregroundStyle(.secondary)

            if let errorMessage {
                Text(errorMessage)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button(L10n.text(.claudeStatusLineConsentLaterButton)) {
                    onLater()
                }
                .keyboardShortcut(.cancelAction)

                Button(L10n.text(.settingsClaudeStatusLineEnableButton)) {
                    Task {
                        do {
                            errorMessage = nil
                            try await onEnable()
                        } catch {
                            errorMessage = error.localizedDescription
                        }
                    }
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 440)
    }
}
