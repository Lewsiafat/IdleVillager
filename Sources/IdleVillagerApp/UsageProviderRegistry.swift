import Foundation
import IdleVillagerCore

/// 所有用量資料來源的單一註冊點。
///
/// 目前以 `FakeUsageProvider` 提供示範資料；三個真實來源（Claude Code、agy、Codex）
/// 合併進主分支後，只需在 `makeProviders()` 中替換對應的 Provider 即可。
enum UsageProviderRegistry {
    static func makeProviders() -> [any UsageProvider] {
        FakeUsageProvider.demoProviders()
    }
}
