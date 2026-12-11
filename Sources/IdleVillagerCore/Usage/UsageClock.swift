import Foundation

/// 用量輪詢與過期判定使用的時鐘與等待接縫（seam）。
///
/// 正式環境使用 `SystemUsageClock`（`Date.init` 與 `Task.sleep`）；
/// 測試可注入可控的假時鐘，不需等待真實時間即可驗證輪詢間隔、取消與過期判定。
public protocol UsageClock: Sendable {
    var now: Date { get }
    func sleep(for interval: TimeInterval) async throws
}

/// 以系統時間與 `Task.sleep` 實作的正式時鐘。
public struct SystemUsageClock: UsageClock {
    public init() {}

    public var now: Date { Date() }

    public func sleep(for interval: TimeInterval) async throws {
        try await Task.sleep(for: .seconds(interval))
    }
}
