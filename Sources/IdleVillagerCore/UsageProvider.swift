import Foundation

/// 單一用量來源的讀取介面（與 `HerdrAdapter` 平行，每個來源一個實作）。
///
/// 實作負責本機檔案讀取或 CLI subprocess 呼叫，並將來源格式轉成 `UsageSnapshot`；
/// 只可解析用量相關欄位，不可讀取或保存對話內容、Prompt、密碼或 API Key，
/// 也不由 App 自行讀取 OAuth token 呼叫外部 API。
///
/// 排程輪詢由 App 層或上層協調器負責；Provider 本身只在被呼叫 `fetchUsage()` 時執行一次查詢。
public protocol UsageProvider: Sendable {
    /// 此 Provider 對應的來源識別碼。
    nonisolated var providerID: UsageProviderID { get }

    /// 讀取此來源目前的用量快照。
    ///
    /// 單一來源可能回傳多個模型群組（例如 agy 的 Gemini 與 3P）。
    /// 已知的未登入、無快照或指令失敗應優先回傳帶有明確原因的 `.unknown` 或 `.unavailable` 快照；
    /// 若拋出非預期錯誤，上層彙整器會將其轉為 `.unavailable`，不影響其他來源。
    func fetchUsage() async throws -> [UsageSnapshot]
}
