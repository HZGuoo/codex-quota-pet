import SwiftUI
import CodexQuotaPetCore

struct TokenUsageCard: View {
    @ObservedObject var store: TokenDisplayStore
    let mode: TokenUsageDisplayMode
    @State private var hoveredTokenDay: Date?

    @ViewBuilder
    var body: some View {
        switch mode {
        case .today:
            todayTokenUsageCard
        case .last30Days:
            recentTokenUsageCard
        }
    }

    private var todayTokenUsageCard: some View {
        let initialized = store.today != nil
        let days = completedCloudTokenDays
        let total = store.today ?? 0
        let maximum = max(1, days.map(\.usage.totalTokens).max() ?? 0)
        let selectedDay = hoveredTokenDay.flatMap { selected in
            days.first(where: { $0.day == selected })
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("当天 Token")
                        .font(.caption.weight(.semibold))
                    Text("本地实时 · 00:00 至今")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: -1) {
                    Text(initialized ? tokenCountText(total) : "--")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(AuroraStyle.accentBlue)
                        .monospacedDigit()
                    Text("tokens")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                if let selectedDay {
                    Text("云端 \(tokenDayText(selectedDay.day))  \(tokenCountText(selectedDay.usage.totalTokens))")
                        .foregroundStyle(AuroraStyle.accentPurple)
                } else {
                    Text(todayTokenStatusText(initialized: initialized, total: total))
                        .foregroundStyle(store.unavailable ? Color.orange : Color.secondary)
                }
                Spacer()
            }
            .font(.system(size: 9.5, weight: .medium))
            .monospacedDigit()

            tokenUsageBars(days: days, maximum: maximum)

            tokenUsageDateAxis(days: days)

            Spacer(minLength: 0)
        }
        .padding(9)
        .frame(height: 142, alignment: .top)
        .background(tokenCardBackground)
        .overlay(tokenCardBorder)
        .onDisappear { hoveredTokenDay = nil }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            initialized
                ? "当天本地实时 Token 总量 \(total)，图表为云端最近 30 天用量"
                : "正在读取当天本地 Token 使用"
        )
    }

    private var recentTokenUsageCard: some View {
        let days = completedCloudTokenDays
        let initialized = store.cloud != nil
        let total = days.reduce(CodexTokenUsage.zero) { $0 + $1.usage }.totalTokens
        let average = days.isEmpty ? 0 : total / Int64(days.count)
        let peak = days.map(\.usage.totalTokens).max() ?? 0
        let maximum = max(1, peak)
        let selectedDay = hoveredTokenDay.flatMap { selected in
            days.first(where: { $0.day == selected })
        }

        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("最近 30 天 Token")
                        .font(.caption.weight(.semibold))
                    Text("Codex 云端每日总量")
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                VStack(alignment: .trailing, spacing: -1) {
                    Text(initialized ? tokenCountText(total) : "--")
                        .font(.system(size: 19, weight: .bold, design: .rounded))
                        .foregroundStyle(AuroraStyle.accentBlue)
                        .monospacedDigit()
                    Text("tokens")
                        .font(.system(size: 8.5))
                        .foregroundStyle(.secondary)
                }
            }

            HStack {
                if let selectedDay {
                    Text("\(tokenDayText(selectedDay.day))  \(tokenCountText(selectedDay.usage.totalTokens))")
                        .foregroundStyle(AuroraStyle.accentPurple)
                } else {
                    Text(recentTokenStatusText(initialized: initialized))
                        .foregroundStyle(store.unavailable ? Color.orange : Color.secondary)
                }
                Spacer()
            }
            .font(.system(size: 9.5, weight: .medium))
            .monospacedDigit()

            tokenUsageBars(days: days, maximum: maximum)

            tokenUsageDateAxis(days: days)

            HStack {
                Text("日均 \(initialized ? tokenCountText(average) : "--")")
                Spacer()
                Text("峰值 \(initialized ? tokenCountText(peak) : "--")")
            }
            .font(.system(size: 9.5, weight: .medium))
            .foregroundStyle(.secondary)
            .monospacedDigit()
        }
        .padding(9)
        .frame(height: 142, alignment: .top)
        .background(tokenCardBackground)
        .overlay(tokenCardBorder)
        .onDisappear { hoveredTokenDay = nil }
        .accessibilityElement(children: .combine)
        .accessibilityLabel(
            initialized
                ? "最近 30 个完整自然日 Token 共 \(total)，日均 \(average)，峰值 \(peak)"
                : "正在同步最近 30 天云端 Token 使用"
        )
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
                            ? AuroraStyle.accentPurple
                            : AuroraStyle.accentBlue.opacity(day.usage.totalTokens > 0 ? 0.88 : 0.15)
                    )
                    .frame(maxWidth: .infinity)
                    .frame(
                        height: max(
                            2,
                            39 * CGFloat(day.usage.totalTokens) / CGFloat(maximum)
                        )
                    )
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
        .frame(height: 39, alignment: .bottom)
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
            .font(.system(size: 8.5))
            .foregroundStyle(.tertiary)
            .monospacedDigit()
        }
    }

    private var tokenCardBackground: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .fill(
                LinearGradient(
                    colors: [
                        AuroraStyle.accentBlue.opacity(0.065),
                        AuroraStyle.accentPurple.opacity(0.055)
                    ],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
    }

    private var tokenCardBorder: some View {
        RoundedRectangle(cornerRadius: 9, style: .continuous)
            .strokeBorder(AuroraStyle.accentPurple.opacity(0.16), lineWidth: 0.6)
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
