import Foundation
import IdleVillagerCore

/// 所有真實用量資料來源的單一註冊點。
///
/// 依設定的已啟用來源集合建立對應的真實 Provider（Claude Code、agy、Codex）；
/// `FakeUsageProvider` 僅供單元測試與開發／預覽模式使用。
enum UsageProviderRegistry {
    static func makeProviders(
        enabledProviders: Set<UsageProviderID> = Set(UsageProviderID.allCases)
    ) -> [any UsageProvider] {
        var providers: [any UsageProvider] = []
        if enabledProviders.contains(.claude) {
            providers.append(ClaudeUsageProvider.live())
        }
        if enabledProviders.contains(.agy) {
            providers.append(AgyUsageProvider.live())
        }
        if enabledProviders.contains(.codex) {
            providers.append(CodexUsageProvider.live())
        }
        return providers
    }
}
