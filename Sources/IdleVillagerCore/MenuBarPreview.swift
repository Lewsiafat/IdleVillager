import Foundation

extension StoreSnapshot {
    /// 設定視窗「選單列預覽」用的示範快照，內容取自 `SessionSnapshot.demo`，狀態經 `StateNormalizer` 正規化。
    ///
    /// 數量模式使用完整示範（7 個 Session）。少量角色模式只取前幾個 Session，數量低於
    /// `MenuBarPresentation.defaultFewCharactersThreshold`，否則預覽會自動退回數量模式，看不到角色。
    ///
    /// - Parameter menuBarMode: 使用者目前選的選單列模式。
    public static func menuBarPreview(for menuBarMode: MenuBarMode) -> StoreSnapshot {
        let allSessions = SessionSnapshot.demo.sessions
        let sessions = switch menuBarMode {
        case .counts: allSessions
        case .fewCharacters: Array(allSessions.prefix(MenuBarPresentation.defaultFewCharactersThreshold - 1))
        }
        // 預覽是固定的示範資料，不做過期判定。
        let result = normalizedEntries(from: sessions) { _ in false }
        return StoreSnapshot(
            connectionState: .connected,
            sourceDescription: SourceDescription.demo,
            lastUpdatedAt: result.sessions.map(\.session.updatedAt).max(),
            sessions: result.sessions,
            counts: result.counts
        )
    }
}

extension UsageAggregateSnapshot {
    /// 設定視窗「選單列預覽」用的示範用量快照，讓開啟或關閉「在選單列顯示用量摘要」時能即時預覽效果。
    public static func menuBarPreview(at now: Date = Date()) -> UsageAggregateSnapshot {
        UsageAggregator.aggregate(
            snapshots: FakeUsageProvider.demoSnapshots(at: now),
            at: now,
            staleThreshold: UsageAggregator.defaultStaleThreshold
        )
    }
}
