import SwiftUI
import IdleVillagerCore

/// 獨立用量側邊面板內容：完全渲染 Core 的 `UsageSectionModel`，不自行推論百分比、重置倒數或過期狀態。
///
/// 面板可見時才啟動 10 秒週期的 `TimelineView`，隱藏時不持續重繪。
struct UsageSectionView: View {
    let usageSnapshot: UsageAggregateSnapshot
    var isVisible: Bool = true
    var maxContentHeight: CGFloat = 560
    @State private var listContentHeight: CGFloat?
    @Environment(AppSettings.self) private var settings

    var body: some View {
        if isVisible {
            // 每 10 秒重繪一次，讓「最後更新 x 分鐘前」與重置倒數保持準確。
            TimelineView(.periodic(from: .now, by: 10)) { context in
                panelContent(now: context.date)
            }
        } else {
            panelContent(now: usageSnapshot.evaluatedAt)
        }
    }

    @ViewBuilder
    private func panelContent(now: Date) -> some View {
        let model = UsageSectionModel(
            snapshot: usageSnapshot,
            settings: settings,
            now: now
        )
        if model.isVisible {
            VStack(alignment: .leading, spacing: 0) {
                header(model, now: now)
                Divider()
                if let emptyStateText = model.emptyStateText {
                    Text(emptyStateText)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 20)
                } else {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 6) {
                            ForEach(model.rows) { row in
                                UsageRowView(row: row)
                            }
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 8)
                        .onGeometryChange(for: CGFloat.self) { proxy in
                            proxy.size.height
                        } action: { height in
                            listContentHeight = height
                        }
                    }
                    .frame(height: listContentHeight.map { min($0, maxContentHeight) })
                    .frame(maxHeight: maxContentHeight)
                }
            }
        }
    }

    private func header(_ model: UsageSectionModel, now: Date) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "gauge.with.dots.needle.33percent")
                .font(.callout.weight(.semibold))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(model.title)
                .font(.headline)
            Spacer()
            Text(model.lastUpdatedText(now: now))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .help(model.lastUpdatedAt.map { $0.formatted(date: .abbreviated, time: .standard) } ?? "")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// 用量區中的單一列（一個來源或模型群組）。
private struct UsageRowView: View {
    let row: UsageSectionModel.Row
    @Environment(\.popoverBackgroundStyle) private var backgroundStyle

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(row.title)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                Spacer(minLength: 8)
                Text(row.primaryText)
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(primaryTextStyle)
                    .lineLimit(1)
            }
            if let resetText = row.resetText {
                Text(resetText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let todayTokensText = row.todayTokensText {
                Text(todayTokensText)
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background {
            let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)
            ZStack {
                if let backing = backgroundStyle.workspaceCardBackingOpacity {
                    shape.fill(.background.opacity(backing))
                }
                shape.fill(.quaternary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(row.accessibilityText)
    }

    private var primaryTextStyle: AnyShapeStyle {
        switch row.statusKind {
        case .ok:
            return row.isStale ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary)
        case .unknown, .unavailable:
            return AnyShapeStyle(.secondary)
        }
    }
}
