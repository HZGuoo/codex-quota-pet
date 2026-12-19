import SwiftUI
import CodexQuotaPetCore

struct TokenUsageCard: View {
    @ObservedObject var store: TokenDisplayStore
    let mode: TokenUsageDisplayMode
    private let chartHeight: CGFloat = 58
    @State private var hoveredTokenDay: Date?

    var body: some View {
        let days = completedCloudTokenDays
        let today = mode == .today
        let ready = today ? store.today != nil : store.cloud != nil
        let total = today ? (store.today ?? 0) : days.reduce(CodexTokenUsage.zero) { $0 + $1.usage }.totalTokens
        let peak = days.map(\.usage.totalTokens).max() ?? 0
        let average = days.isEmpty ? 0 : total / Int64(days.count)
        let selected = days.first { $0.day == hoveredTokenDay }
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(today ? "当天 Token" : "近 30 天 Token").font(.subheadline.bold())
                    Text(today ? "本地实时" : "云端总量").foregroundStyle(.secondary).font(.caption)
                }
                Spacer()
                Text(ready ? tokenCountText(total) : "--")
                    .font(.system(size: 20, weight: .bold, design: .rounded)).monospacedDigit()
            }
            Divider()
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Image(systemName: "chart.bar.fill").frame(width: 14)
                    Text(historyCaption(selected: selected, today: today, average: average, peak: peak))
                        .monospacedDigit()
                        .foregroundStyle(store.unavailable && selected == nil ? Color.orange : .primary)
                }
                .font(.system(size: 12, weight: .semibold))
                .frame(maxWidth: .infinity, alignment: .leading)
                .frame(height: 16)
                tokenUsageBars(days: days, maximum: max(1, peak))
                    .padding(.top, 5)
                tokenUsageDateAxis(days: days).frame(height: 14)
            }.font(.caption.weight(.medium)).frame(maxWidth: .infinity, alignment: .leading)
        }
        .lineLimit(1).padding(8)
        .frame(height: 153)
        .background(tokenCardBackground).overlay(tokenCardBorder)
        .onDisappear { hoveredTokenDay = nil }
        .accessibilityElement(children: .combine)
        .accessibilityHint(Text(today ? todayTokenStatusText(initialized: ready, total: total) : recentTokenStatusText(initialized: ready)))
    }

    private func historyCaption(selected: CodexDailyTokenUsage?, today: Bool, average: Int64, peak: Int64) -> String {
        if let selected {
            return "\(tokenDayText(selected.day)) · \(tokenCountText(selected.usage.totalTokens))"
        }
        if store.unavailable { return "云端图表暂不可用" }
        if store.cloud == nil { return "正在同步云端图表…" }
        return today ? "云端近 30 天" : "日均 \(tokenCountText(average)) · 峰值 \(tokenCountText(peak))"
    }

    private var completedCloudTokenDays: [CodexDailyTokenUsage] {
        let calendar = Calendar.autoupdatingCurrent
        return Array(
            (store.cloud ?? [])
                .filter { !calendar.isDateInToday($0.day) }
                .suffix(30)
        )
    }

    private func todayTokenStatusText(initialized: Bool, total: Int64) -> String {
        guard initialized else { return "正在读取本地 Token 使用…" }
        if store.unavailable {
            return total == 0
                ? "当天暂无本地使用 · 云端图表不可用"
                : "当天本地实时 · 云端图表暂不可用"
        }
        guard store.cloud != nil else {
            return "当天本地实时 · 正在同步云端图表…"
        }
        return total == 0
            ? "当天暂无本地使用 · 图表为云端近 30 天"
            : "当天本地实时 · 图表为云端近 30 天"
    }

    private func recentTokenStatusText(initialized: Bool) -> String {
        if store.unavailable { return "云端用量暂不可用" }
        return initialized ? "悬停柱形查看每天用量" : "正在同步云端 Token 使用…"
    }

    private func tokenUsageBars(
        days: [CodexDailyTokenUsage],
        maximum: Int64
    ) -> some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(days) { day in
                let isHovered = hoveredTokenDay == day.day
                RoundedRectangle(cornerRadius: 1.5, style: .continuous)
                    .fill(
                        isHovered
                            ? AnyShapeStyle(AuroraStyle.accent)
                            : AnyShapeStyle(AuroraStyle.tide.opacity(day.usage.totalTokens > 0 ? 1 : 0.18))
                    )
                    .frame(maxWidth: .infinity)
                    .frame(
                        height: max(
                            2,
                            chartHeight * CGFloat(day.usage.totalTokens) / CGFloat(maximum)
                        )
                    )
                    .frame(height: chartHeight, alignment: .bottom)
                    .contentShape(Rectangle())
                    .onHover { hovering in
                        if hovering {
                            hoveredTokenDay = day.day
                        } else if hoveredTokenDay == day.day {
                            hoveredTokenDay = nil
                        }
                    }
            }
        }
        .frame(height: chartHeight, alignment: .bottom)
    }

    @ViewBuilder
    private func tokenUsageDateAxis(days: [CodexDailyTokenUsage]) -> some View {
        if let first = days.first, let last = days.last {
            HStack {
                Text(tokenDayText(first.day))
                Spacer()
                Text(tokenDayText(days[days.count / 2].day))
                Spacer()
                Text(tokenDayText(last.day))
            }
            .font(.system(size: 11, weight: .medium))
            .foregroundStyle(Color.primary.opacity(0.8))
            .monospacedDigit()
        }
    }

    private var tokenCardBackground: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.18),
                        AuroraStyle.lagoon.opacity(0.045)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
    }

    private var tokenCardBorder: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(Color.white.opacity(0.48), lineWidth: 0.6)
    }

    private func tokenCountText(_ count: Int64) -> String {
        if count >= 1_000_000 {
            return compactDecimal(Double(count) / 1_000_000, digits: count >= 10_000_000 ? 1 : 2) + "M"
        }
        if count >= 1_000 {
            return compactDecimal(Double(count) / 1_000, digits: 1) + "K"
        }
        return "\(count)"
    }

    private func compactDecimal(_ value: Double, digits: Int) -> String {
        var text = String(format: "%.*f", locale: Locale(identifier: "en_US_POSIX"), digits, value)
        while text.contains(".") && text.last == "0" { text.removeLast() }
        if text.last == "." { text.removeLast() }
        return text
    }

    private func tokenDayText(_ date: Date) -> String {
        date.formatted(.dateTime.month(.defaultDigits).day(.defaultDigits))
    }
}
