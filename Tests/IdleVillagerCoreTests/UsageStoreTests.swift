import Foundation
import Observation
import Testing
@testable import IdleVillagerCore

/// 測試用可控時鐘：不等待真實時間，透過 `advance(by:)` 精準推進並喚醒等待中的 `sleep(for:)`。
final class FakeUsageClock: UsageClock, @unchecked Sendable {
    private struct Waiter {
        let id: UUID
        let interval: TimeInterval
        let continuation: CheckedContinuation<Void, any Error>
    }

    private let lock = NSLock()
    private var currentDate: Date
    private var recordedIntervals: [TimeInterval] = []
    private var waiters: [Waiter] = []
    private var sleepSignalContinuations: [CheckedContinuation<Void, Never>] = []

    init(now: Date = Date(timeIntervalSince1970: 1_765_000_000)) {
        self.currentDate = now
    }

    var now: Date {
        lock.withLock { currentDate }
    }

    var sleptIntervals: [TimeInterval] {
        lock.withLock { recordedIntervals }
    }

    var pendingSleepCount: Int {
        lock.withLock { waiters.count }
    }

    func sleep(for interval: TimeInterval) async throws {
        try Task.checkCancellation()
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                let signalers: [CheckedContinuation<Void, Never>] = lock.withLock {
                    recordedIntervals.append(interval)
                    waiters.append(Waiter(id: id, interval: interval, continuation: continuation))
                    let current = sleepSignalContinuations
                    sleepSignalContinuations.removeAll()
                    return current
                }
                for signaler in signalers {
                    signaler.resume()
                }
            }
        } onCancel: {
            let cancelled: CheckedContinuation<Void, any Error>? = self.lock.withLock {
                guard let index = self.waiters.firstIndex(where: { $0.id == id }) else { return nil }
                return self.waiters.remove(at: index).continuation
            }
            cancelled?.resume(throwing: CancellationError())
        }
    }

    /// 等待直到累計記錄到至少 `count` 次 `sleep(for:)` 呼叫。
    func waitForSleepCount(_ count: Int, timeoutNanoseconds: UInt64 = 2_000_000_000) async {
        let deadline = ContinuousClock.now + .nanoseconds(Int64(timeoutNanoseconds))
        while true {
            let reached = lock.withLock { recordedIntervals.count >= count }
            if reached { return }
            if ContinuousClock.now >= deadline { return }
            await withCheckedContinuation { continuation in
                let alreadyReached: Bool = lock.withLock {
                    if recordedIntervals.count >= count {
                        return true
                    }
                    sleepSignalContinuations.append(continuation)
                    return false
                }
                if alreadyReached {
                    continuation.resume()
                }
            }
        }
    }

    /// 推進時鐘時間，並喚醒目前正在等待的 sleep（若有）。
    func advance(by interval: TimeInterval, wakeWaiters: Bool = true) {
        let toWake: [Waiter] = lock.withLock {
            currentDate = currentDate.addingTimeInterval(interval)
            guard wakeWaiters else { return [] }
            let current = waiters
            waiters.removeAll()
            return current
        }
        for waiter in toWake {
            waiter.continuation.resume()
        }
    }
}

/// 測試用可控 Provider：可記錄呼叫次數、並發數，或透過 gate 卡住指定呼叫。
actor ControlledUsageProvider: UsageProvider {
    nonisolated let providerID: UsageProviderID

    private(set) var fetchCount = 0
    private(set) var activeFetches = 0
    private(set) var maxConcurrentFetches = 0
    private var handler: @Sendable (Int) async throws -> [UsageSnapshot]
    private var fetchWaiters: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []

    init(
        providerID: UsageProviderID,
        handler: @escaping @Sendable (Int) async throws -> [UsageSnapshot]
    ) {
        self.providerID = providerID
        self.handler = handler
    }

    func setHandler(_ newHandler: @escaping @Sendable (Int) async throws -> [UsageSnapshot]) {
        self.handler = newHandler
    }

    func fetchUsage() async throws -> [UsageSnapshot] {
        fetchCount += 1
        let callIndex = fetchCount
        activeFetches += 1
        if activeFetches > maxConcurrentFetches {
            maxConcurrentFetches = activeFetches
        }
        notifyFetchWaiters()
        defer {
            activeFetches -= 1
        }
        return try await handler(callIndex)
    }

    func waitForFetchCount(_ target: Int) async {
        if fetchCount >= target { return }
        await withCheckedContinuation { continuation in
            fetchWaiters.append((targetCount: target, continuation: continuation))
        }
    }

    private func notifyFetchWaiters() {
        var remaining: [(targetCount: Int, continuation: CheckedContinuation<Void, Never>)] = []
        for waiter in fetchWaiters {
            if fetchCount >= waiter.targetCount {
                waiter.continuation.resume()
            } else {
                remaining.append(waiter)
            }
        }
        fetchWaiters = remaining
    }
}

/// 簡單的一次性開關，用來在測試中精準控制慢請求何時結束。
actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var enteredWaiters: [CheckedContinuation<Void, Never>] = []
    private var enteredCount = 0

    func wait() async {
        enteredCount += 1
        let signalers = enteredWaiters
        enteredWaiters.removeAll()
        for signaler in signalers {
            signaler.resume()
        }
        if isOpen { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func waitUntilEntered() async {
        if enteredCount > 0 { return }
        await withCheckedContinuation { continuation in
            enteredWaiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let current = waiters
        waiters.removeAll()
        for waiter in current {
            waiter.resume()
        }
    }
}

private final class AtomicFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    func set() {
        lock.withLock { value = true }
    }

    var isSet: Bool {
        lock.withLock { value }
    }
}

@MainActor
private func makeSettings(
    usageEnabled: Bool = true,
    claude: Bool = true,
    agy: Bool = false,
    codex: Bool = false,
    intervalMinutes: Int = 5
) -> AppSettings {
    let settings = AppSettings(store: InMemorySettingsStore())
    settings.usageEnabled = usageEnabled
    settings.usageClaudeEnabled = claude
    settings.usageAgyEnabled = agy
    settings.usageCodexEnabled = codex
    settings.usagePollingIntervalMinutes = intervalMinutes
    return settings
}

private func makeOKSnapshot(
    provider: UsageProviderID,
    fiveHourPercent: Double,
    updatedAt: Date
) -> UsageSnapshot {
    UsageSnapshot(
        provider: provider,
        fiveHour: QuotaWindow(usedPercent: UsagePercent(used: fiveHourPercent)!),
        updatedAt: updatedAt,
        quotaStatus: .ok,
        tokenStatus: .ok
    )
}

@Suite("UsageStore 核心行為與 Bug 修正")
@MainActor
struct UsageStoreTests {
    // MARK: - 輪詢間隔

    @Test("start() 依設定的輪詢間隔反覆收集，修改間隔後立即改用新間隔")
    func pollingIntervalAndReschedule() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, intervalMinutes: 5)
        let provider = ControlledUsageProvider(providerID: .claude) { _ in
            [makeOKSnapshot(provider: .claude, fiveHourPercent: 25, updatedAt: clock.now)]
        }

        let store = UsageStore(providers: [provider], settings: settings, clock: clock)
        store.start()
        defer { store.stop() }

        await clock.waitForSleepCount(1)
        #expect(await provider.fetchCount == 1)
        #expect(clock.sleptIntervals == [300])

        // 推進 5 分鐘，應觸發第二次收集並再次等待 300 秒
        clock.advance(by: 300)
        await clock.waitForSleepCount(2)
        #expect(await provider.fetchCount == 2)
        #expect(clock.sleptIntervals == [300, 300])

        // 改為 2 分鐘，應立即重新收集並改用 120 秒間隔
        settings.usagePollingIntervalMinutes = 2
        await clock.waitForSleepCount(3)
        #expect(await provider.fetchCount == 3)
        #expect(clock.sleptIntervals == [300, 300, 120])
    }

    // MARK: - 停用來源與快取保留

    @Test("停用個別來源或總開關後不再呼叫該 provider，並清空已停用來源資料")
    func disabledProviderIsNotCalled() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, codex: true)
        let claude = ControlledUsageProvider(providerID: .claude) { _ in
            [makeOKSnapshot(provider: .claude, fiveHourPercent: 20, updatedAt: clock.now)]
        }
        let codex = ControlledUsageProvider(providerID: .codex) { _ in
            [makeOKSnapshot(provider: .codex, fiveHourPercent: 40, updatedAt: clock.now)]
        }

        let store = UsageStore(providers: [claude, codex], settings: settings, clock: clock)
        await store.refreshNow()
        #expect(await claude.fetchCount == 1)
        #expect(await codex.fetchCount == 1)
        #expect(store.snapshot.entries.count == 2)

        // 停用 codex 後只應呼叫 claude
        settings.usageCodexEnabled = false
        await store.refreshNow()
        #expect(await claude.fetchCount == 2)
        #expect(await codex.fetchCount == 1)
        #expect(store.snapshot.entries.map(\.snapshot.provider) == [.claude])

        // 關閉總開關後兩個都不再呼叫，且清單清空
        settings.usageEnabled = false
        await store.refreshNow()
        #expect(await claude.fetchCount == 2)
        #expect(await codex.fetchCount == 1)
        #expect(store.snapshot.entries.isEmpty)
    }

    @Test("啟用清單改變時保留未變 provider 的快取實例，僅建立新增來源與移除停用來源")
    func preservesCachedProvidersWhenEnabledSetChanges() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, agy: false, codex: false)

        var createdBatches: [Set<UsageProviderID>] = []
        let store = UsageStore(
            providerFactory: { missing in
                createdBatches.append(missing)
                return missing.map { id in
                    ControlledUsageProvider(providerID: id) { _ in
                        [makeOKSnapshot(provider: id, fiveHourPercent: 10, updatedAt: clock.now)]
                    }
                }
            },
            settings: settings,
            clock: clock
        )

        // 第一次只建立 claude
        await store.refreshNow()
        #expect(createdBatches == [[.claude]])

        // 加上 codex：claude 應重用快取，只向 factory 請求 codex
        settings.usageCodexEnabled = true
        await store.refreshNow()
        #expect(createdBatches == [[.claude], [.codex]])

        // 停用 codex 再重新啟用：claude 仍不重建，只有 codex 被重建
        settings.usageCodexEnabled = false
        await store.refreshNow()
        #expect(createdBatches == [[.claude], [.codex]])

        settings.usageCodexEnabled = true
        await store.refreshNow()
        #expect(createdBatches == [[.claude], [.codex], [.codex]])
    }

    // MARK: - Bug 1: 並發重入與過時結果覆蓋

    @Test("Bug 1：重啟輪詢時保證同一時間只有一個 refresh，且較晚完成的舊結果不覆蓋新結果")
    func concurrentRestartDoesNotOverlapOrOverwriteWithStaleResult() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, intervalMinutes: 5)
        let firstCallGate = AsyncGate()

        let provider = ControlledUsageProvider(providerID: .claude) { callIndex in
            if callIndex == 1 {
                // 模擬慢請求：即使外部取消也稍晚才回傳舊數值 10%
                await firstCallGate.wait()
                return [makeOKSnapshot(provider: .claude, fiveHourPercent: 10, updatedAt: clock.now)]
            }
            return [makeOKSnapshot(provider: .claude, fiveHourPercent: 80, updatedAt: clock.now)]
        }

        let store = UsageStore(providers: [provider], settings: settings, clock: clock)
        store.start()
        defer { store.stop() }

        // 等第一次 refresh 進入 provider 並卡住
        await firstCallGate.waitUntilEntered()

        // 變更間隔觸發 restartPolling（啟動第二次 refresh）
        settings.usagePollingIntervalMinutes = 2
        // 給 MainActor Task 機會執行 restartPolling
        await Task.yield()
        await Task.yield()

        // 放行第一次慢請求，等待第二次完成並進入 sleep
        await firstCallGate.open()
        await clock.waitForSleepCount(1)

        // 同一時間絕對不允許超過 1 個 refresh 在呼叫 provider
        #expect(await provider.maxConcurrentFetches == 1)
        // 最終快照必須是第二次的新結果 80%，不能被舊結果 10% 覆蓋
        let percent = store.snapshot.entries.first?.snapshot.fiveHour?.usedPercent.rounded
        #expect(percent == 80)
    }

    @Test("Bug 1：statusLine 事件與輪詢同時觸發時保持單飛且不讓舊結果覆蓋新結果")
    func statusLineEventSerializesWithOngoingRefresh() async throws {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, intervalMinutes: 5)
        let tempRoot = FileManager.default.temporaryDirectory
            .appendingPathComponent("idlevillager-usagestore-test-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempRoot) }

        let paths = ClaudeStatusLinePaths(
            supportDirectory: tempRoot.appendingPathComponent("support", isDirectory: true),
            claudeSettingsURL: tempRoot.appendingPathComponent("claude/settings.json", isDirectory: false)
        )
        let manager = ClaudeStatusLineManager(paths: paths)
        let firstCallGate = AsyncGate()

        let provider = ControlledUsageProvider(providerID: .claude) { callIndex in
            if callIndex == 1 {
                await firstCallGate.wait()
                return [makeOKSnapshot(provider: .claude, fiveHourPercent: 15, updatedAt: clock.now)]
            }
            return [makeOKSnapshot(provider: .claude, fiveHourPercent: 90, updatedAt: clock.now)]
        }

        let store = UsageStore(
            providers: [provider],
            settings: settings,
            statusLineManager: manager,
            clock: clock
        )
        store.start()
        defer { store.stop() }

        await firstCallGate.waitUntilEntered()
        // 讓 statusLineObservationTask 完成訂閱
        await Task.yield()
        await Task.yield()

        // 透過暫存目錄啟用 statusline，觸發 statusChanges() 事件
        _ = try await manager.enable(now: clock.now)
        await Task.yield()
        await Task.yield()

        await firstCallGate.open()
        await provider.waitForFetchCount(2)
        await clock.waitForSleepCount(1)

        #expect(await provider.maxConcurrentFetches == 1)
        let percent = store.snapshot.entries.first?.snapshot.fiveHour?.usedPercent.rounded
        #expect(percent == 90)
    }

    @Test("Bug 1：stop() 後才完成的舊 refresh 結果不會寫入 snapshot")
    func stoppedRefreshDoesNotWriteSnapshot() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true)
        let gate = AsyncGate()

        let provider = ControlledUsageProvider(providerID: .claude) { _ in
            await gate.wait()
            return [makeOKSnapshot(provider: .claude, fiveHourPercent: 55, updatedAt: clock.now)]
        }

        let store = UsageStore(providers: [provider], settings: settings, clock: clock)
        store.start()
        await gate.waitUntilEntered()

        store.stop()
        await gate.open()
        await Task.yield()
        await Task.yield()

        #expect(store.snapshot.entries.isEmpty)
    }

    // MARK: - Bug 2: stop() 後設定變更不應讓輪詢復活

    @Test("Bug 2：stop() 解除設定監聽，之後設定變更不會讓輪詢復活")
    func stopDisablesSettingsObservation() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, intervalMinutes: 5)
        let provider = ControlledUsageProvider(providerID: .claude) { _ in
            [makeOKSnapshot(provider: .claude, fiveHourPercent: 30, updatedAt: clock.now)]
        }

        let store = UsageStore(providers: [provider], settings: settings, clock: clock)
        store.start()
        await clock.waitForSleepCount(1)
        #expect(await provider.fetchCount == 1)

        store.stop()
        // 變更設定數次，等待數個排程輪次
        settings.usagePollingIntervalMinutes = 3
        settings.usageCodexEnabled = true
        for _ in 0..<10 {
            await Task.yield()
        }

        // 停止後不應再呼叫 provider，也不應新增 sleep
        #expect(await provider.fetchCount == 1)
        #expect(clock.sleptIntervals.count == 1)
    }

    // MARK: - Bug 3: refreshStaleness() 無可見變化時不更新 snapshot

    @Test("Bug 3：refreshStaleness() 在過期狀態未變時不觸發 snapshot 變更，過期後才更新")
    func refreshStalenessSkipsNoOpSnapshotUpdate() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, intervalMinutes: 5) // 過期門檻 = 600 秒
        let provider = ControlledUsageProvider(providerID: .claude) { _ in
            [makeOKSnapshot(provider: .claude, fiveHourPercent: 45, updatedAt: clock.now)]
        }

        let store = UsageStore(providers: [provider], settings: settings, clock: clock)
        await store.refreshNow()
        let initialEvaluatedAt = store.snapshot.evaluatedAt
        #expect(store.snapshot.entries.first?.isStale == false)

        // 時間前進 10 秒（尚未過期），監聽 snapshot 是否被重新指派
        let didNotifyBeforeStale = AtomicFlag()
        withObservationTracking {
            _ = store.snapshot
        } onChange: {
            didNotifyBeforeStale.set()
        }

        clock.advance(by: 10, wakeWaiters: false)
        store.refreshStaleness()

        #expect(didNotifyBeforeStale.isSet == false)
        #expect(store.snapshot.evaluatedAt == initialEvaluatedAt)
        #expect(store.snapshot.entries.first?.isStale == false)

        // 時間再前進 600 秒（共 610 秒 > 600 秒門檻），應轉為過期並觸發通知
        let didNotifyOnStale = AtomicFlag()
        withObservationTracking {
            _ = store.snapshot
        } onChange: {
            didNotifyOnStale.set()
        }

        clock.advance(by: 600, wakeWaiters: false)
        store.refreshStaleness()

        #expect(didNotifyOnStale.isSet == true)
        #expect(store.snapshot.entries.first?.isStale == true)
    }

    // MARK: - Bug 4: 切換語言不重新收集，且呈現層可即時換語言顯示原因

    @Test("Bug 4：切換 settings.language 不觸發重新收集，既有快照的原因在呈現層會隨語言切換")
    func languageChangeDoesNotRefetchAndPresentationTranslatesReason() async {
        let clock = FakeUsageClock()
        let settings = makeSettings(claude: true, intervalMinutes: 5)
        settings.language = .english

        let provider = ControlledUsageProvider(providerID: .claude) { _ in
            [
                UsageSnapshot.unknown(
                    provider: .claude,
                    reason: ClaudeUsageParser.missingQuotaReason,
                    updatedAt: clock.now
                ),
            ]
        }

        let store = UsageStore(providers: [provider], settings: settings, clock: clock)
        store.start()
        defer { store.stop() }

        await clock.waitForSleepCount(1)
        #expect(await provider.fetchCount == 1)

        // 切換語言後不應重啟輪詢或重新呼叫 provider
        settings.language = .traditionalChinese
        for _ in 0..<10 {
            await Task.yield()
        }
        #expect(await provider.fetchCount == 1)
        #expect(clock.sleptIntervals.count == 1)

        // 不重新收集，直接用同一份 snapshot 在英文與繁體中文下建立 UsageSectionModel，原因應為對應語言
        let enStrings = L10n.strings(for: .english)
        let zhStrings = L10n.strings(for: .traditionalChinese)
        let enModel = L10n.withStrings(enStrings) {
            UsageSectionModel(snapshot: store.snapshot, settings: settings, now: clock.now)
        }
        let zhModel = L10n.withStrings(zhStrings) {
            UsageSectionModel(snapshot: store.snapshot, settings: settings, now: clock.now)
        }

        let enText = enModel.rows.first?.primaryText ?? ""
        let zhText = zhModel.rows.first?.primaryText ?? ""
        #expect(enText != zhText)
        #expect(enText.contains(enStrings.text(.usageClaudeMissingQuota)))
        #expect(zhText.contains(zhStrings.text(.usageClaudeMissingQuota)))
    }
}
