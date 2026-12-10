import Foundation
import Testing
@testable import IdleVillagerCore

@Suite("Usage quota bar")
struct UsageQuotaBarTests {
    typealias Bar = UsageSectionModel.Row.QuotaBar
    typealias Gradient = UsageSectionModel.Row.QuotaGradient

    @Test("每格 5%，四捨五入到最近的格數")
    func filledCellsRounding() {
        #expect(Bar(label: "", usedPercent: 0).filledCells == 0)
        #expect(Bar(label: "", usedPercent: 35).filledCells == 7)
        #expect(Bar(label: "", usedPercent: 37).filledCells == 7)
        #expect(Bar(label: "", usedPercent: 38).filledCells == 8)
        #expect(Bar(label: "", usedPercent: 100).filledCells == 20)
    }

    @Test("有用量就至少亮一格，超出範圍會夾住")
    func clamping() {
        #expect(Bar(label: "", usedPercent: 1).filledCells == 1)
        #expect(Bar(label: "", usedPercent: 150).filledCells == 20)
        #expect(Bar(label: "", usedPercent: -5).filledCells == 0)
    }

    @Test("漸層在 35% 綠、65% 黃、85% 紅，區間外維持端點色")
    func gradientStops() {
        let green = Gradient.stops[0].color
        let yellow = Gradient.stops[1].color
        let red = Gradient.stops[2].color
        #expect(Gradient.color(atPercent: 0) == green)
        #expect(Gradient.color(atPercent: 35) == green)
        #expect(Gradient.color(atPercent: 65) == yellow)
        #expect(Gradient.color(atPercent: 85) == red)
        #expect(Gradient.color(atPercent: 100) == red)
    }

    @Test("兩個顏色點之間線性內插")
    func gradientInterpolation() {
        let mid = Gradient.color(atPercent: 75)
        let yellow = Gradient.stops[1].color
        let red = Gradient.stops[2].color
        #expect(abs(mid.green - (yellow.green + red.green) / 2) < 0.0001)
    }

    @Test("每格取中點百分比的顏色")
    func cellColor() {
        #expect(Gradient.cellColor(index: 0) == Gradient.color(atPercent: 2.5))
        #expect(Gradient.cellColor(index: 19) == Gradient.color(atPercent: 97.5))
    }
}

@Suite("Usage zero-percent windows")
struct UsageZeroPercentTests {
    private func row(fiveHour: Double, weekly: Double) throws -> UsageSectionModel.Row {
        var snapshots = FakeUsageProvider.demoSnapshots(at: zeroTestNow)
        var claude = snapshots[0]
        claude.fiveHour?.usedPercent = try #require(UsagePercent(used: fiveHour))
        claude.weekly?.usedPercent = try #require(UsagePercent(used: weekly))
        snapshots = [claude]
        let aggregate = UsageAggregator.aggregate(snapshots: snapshots, at: zeroTestNow)
        let model = UsageSectionModel(snapshot: aggregate, now: zeroTestNow, timeZone: zeroTestTimeZone)
        return try #require(model.rows.first)
    }

    @Test("0% 的視窗不顯示百分比、進度條與重置時間")
    func hidesZeroWindow() throws {
        let r = try row(fiveHour: 0, weekly: 18)
        #expect(r.quotaBars.count == 1)
        #expect(r.primaryText == "週 18%")
        #expect(r.resetText == "週重置 12/14")
    }

    @Test("兩個視窗都是 0% 時整列不顯示，也不顯示無資料")
    func hidesAllZeroRow() throws {
        var claude = FakeUsageProvider.demoSnapshots(at: zeroTestNow)[0]
        claude.fiveHour?.usedPercent = try #require(UsagePercent(used: 0))
        claude.weekly?.usedPercent = try #require(UsagePercent(used: 0))
        let aggregate = UsageAggregator.aggregate(snapshots: [claude], at: zeroTestNow)
        let model = UsageSectionModel(snapshot: aggregate, now: zeroTestNow, timeZone: zeroTestTimeZone)
        #expect(model.rows.isEmpty)
        #expect(model.emptyStateText == nil)
    }
}

private let zeroTestNow = Date(timeIntervalSince1970: 1_796_889_600)
private let zeroTestTimeZone = TimeZone(secondsFromGMT: 0)!
