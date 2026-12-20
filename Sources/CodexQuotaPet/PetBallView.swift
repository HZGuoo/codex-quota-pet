import AppKit
import SwiftUI
import CodexQuotaPetCore

extension Notification.Name {
    static let collapseCodexQuotaPet = Notification.Name("CodexQuotaPet.collapse")
}

struct PetBallView: View {
    static let compactSize = CGSize(width: 54, height: 54)
    private static let designDiameter: CGFloat = 62
    static let expandedWidth: CGFloat = (318 * compactSize.width / designDiameter).rounded()

    @ObservedObject var store: QuotaStore
    @Environment(\.colorScheme) private var colorScheme
    let onExpansionChanged: (Bool) -> Void
    let onDragChanged: () -> Void
    let onDragEnded: () -> Void
    @GestureState private var dragging = false
    @State private var expanded = false

    var body: some View {
        Group {
            if expanded {
                expandedCard
            } else {
                CompactContent(
                    five: store.snapshot?.fiveHourWindow?.remainingPercent,
                    week: store.snapshot?.weeklyWindow?.remainingPercent,
                    stale: store.state.isStale, mode: store.settings.compactQuotaDisplayMode,
                    visible: store.settings.showPet, tasks: store.taskStatus, dragging: dragging,
                    dark: dark, solid: solid, reduced: reduced, content: { compactBall }
                )
                .equatable()
                .help(petHelpText)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 4)
                .updating($dragging) { _, state, _ in
                    state = true
                }
                .onChanged { _ in
                    onDragChanged()
                }
                .exclusively(before: TapGesture())
                .onEnded { value in
                    switch value {
                    case .first:
                        onDragEnded()
                    case .second:
                        withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                            expanded.toggle()
                            onExpansionChanged(expanded)
                        }
                    }
                }
        )
        .onChange(of: dragging) { active in
            // GestureState also resets on cancellation, which may skip onEnded.
            if !active { onDragEnded() }
        }
        .onReceive(NotificationCenter.default.publisher(for: .collapseCodexQuotaPet)) { _ in
            guard expanded else { return }
            withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                expanded = false
                onExpansionChanged(false)
            }
        }
        .contextMenu {
            Button("立即刷新") { store.refresh() }
            Button(expanded ? "收起详情" : "展开详情") {
                expanded.toggle()
                onExpansionChanged(expanded)
            }
            Menu("额度显示") {
                compactDisplayModeButton("5小时", mode: .fiveHour)
                compactDisplayModeButton("1周", mode: .weekly)
                compactDisplayModeButton("同时显示", mode: .both)
            }
            Divider()
            Button("鼠标穿透") {
                store.mutateSettings { $0.mousePassthrough = true }
            }
            Button("隐藏额度球") {
                store.mutateSettings { $0.showPet = false }
            }
            Divider()
            Button("退出应用", role: .destructive) {
                NSApplication.shared.terminate(nil)
            }
        }
    }

    private func compactDisplayModeButton(
        _ title: String,
        mode: CompactQuotaDisplayMode
    ) -> some View {
        Button {
            store.mutateSettings { $0.compactQuotaDisplayMode = mode }
        } label: {
            if store.settings.compactQuotaDisplayMode == mode {
                Label(title, systemImage: "checkmark")
            } else {
                Text(title)
            }
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var solid
    private var dark: Bool { colorScheme == .dark }
    private var ink: Color { dark ? .white : Color(red: 0.01, green: 0.11, blue: 0.19) }
    private var glass: Color { AuroraStyle.surface(for: colorScheme) }

    // Keep the tooltip current without rebuilding the liquid and ring for sync timestamps.
    private struct CompactContent<Content: View>: View, Equatable {
        let five: Int?
        let week: Int?
        let stale: Bool
        let mode: CompactQuotaDisplayMode
        let visible: Bool
        let tasks: CodexTaskStatusSummary
        let dragging: Bool
        let dark: Bool
        let solid: Bool
        let reduced: Bool
        let content: () -> Content

        nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.five == rhs.five && lhs.week == rhs.week && lhs.stale == rhs.stale
                && lhs.mode == rhs.mode && lhs.visible == rhs.visible && lhs.tasks == rhs.tasks
                && lhs.dragging == rhs.dragging && lhs.dark == rhs.dark
                && lhs.solid == rhs.solid && lhs.reduced == rhs.reduced
        }

        var body: some View { content() }
    }

    private var compactBall: some View {
        let mode = store.settings.compactQuotaDisplayMode
        let five = store.snapshot?.fiveHourWindow
        let week = store.snapshot?.weeklyWindow
        let ring = AuroraStyle.quotaTint(week, weekly: true, stale: store.state.isStale, dark: dark)
        let active = store.taskStatus.hasActivity
        let ringWidth: CGFloat = 4.2
        let inset: CGFloat = 0.35
        let track = dark ? Color(red: 0.26, green: 0.32, blue: 0.28)
                         : Color(red: 0.79, green: 0.86, blue: 0.92)
        return ZStack {
            Circle().fill(.thinMaterial)
            Circle().fill(glass.opacity(solid ? 1 : 0.76))
            if mode != .weekly, let five {
                LiquidQuota(fraction: CGFloat(five.remainingFraction),
                            alertTint: store.state.isStale || five.remainingPercent < 20
                                ? AuroraStyle.quotaTint(five, weekly: false, stale: store.state.isStale, dark: dark) : nil,
                            dragging: dragging, visible: store.settings.showPet)
                    // Measure the liquid inside the ring, overlapping its inner edge
                    // slightly so antialiasing never opens a seam.
                    .clipShape(Circle())
                    .padding(week == nil ? 0 : ringWidth + inset - 0.5)
            }
            // Display mode selects the center content. The outer ring always tracks the week.
            if let week {
                Circle().strokeBorder(track, lineWidth: ringWidth).padding(inset)
                Circle().trim(from: 0, to: CGFloat(week.remainingFraction))
                    .stroke(week.remainingPercent < 20 || store.state.isStale
                                ? AnyShapeStyle(ring) : AnyShapeStyle(AuroraStyle.badge), style: StrokeStyle(lineWidth: ringWidth, lineCap: .round))
                    .rotationEffect(.degrees(-90)).padding(inset + ringWidth / 2)
                    .animation(reduced ? nil : .easeInOut(duration: 0.6), value: week.remainingPercent)
            }
            Circle().strokeBorder(.white.opacity(dark ? 0.28 : 0.72), lineWidth: 0.45)
            VStack(spacing: active ? 0 : 1) {
                if mode == .both {
                    quotaLine(five, weekly: false)
                    quotaLine(week, weekly: true)
                } else {
                    Text(percentText(for: mode == .weekly ? week : five))
                        .font(.system(size: 17, weight: .heavy, design: .rounded))
                        .frame(width: 46, height: 20)
                    periodLabel(mode == .weekly, size: 9)
                }
                if active {
                    compactTaskStatus.frame(width: 32)
                }
            }
            .lineLimit(1).minimumScaleFactor(0.65).monospacedDigit()
            .foregroundStyle(ink)
        }
        // Scale the entire original layout, including text, strokes and wave amplitude.
        .frame(width: Self.designDiameter, height: Self.designDiameter)
        .clipShape(Circle())
        .scaleEffect(Self.compactSize.width / Self.designDiameter)
        .frame(width: Self.compactSize.width, height: Self.compactSize.height)
    }

    private func periodLabel(_ weekly: Bool, size: CGFloat) -> some View {
        return Text(weekly ? "7d" : "5h")
            .font(.system(size: size, weight: .bold, design: .rounded))
            .foregroundStyle(ink)
            .padding(.horizontal, 1)
    }

    private func quotaLine(_ window: QuotaWindow?, weekly: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 1) {
            Text(percentText(for: window))
                .font(.system(size: window?.remainingPercent == 100 ? 10 : 11.5, weight: .heavy, design: .rounded))
            periodLabel(weekly, size: 7).fixedSize()
        }
        .frame(width: store.taskStatus.hasActivity && !weekly ? 42 : 44, height: 14)
    }

    private func quotaWindowRow(title: String, window: QuotaWindow?, weekly: Bool) -> some View {
        let tint = AuroraStyle.quotaTint(window, weekly: weekly, stale: store.state.isStale, dark: dark)
        return VStack(alignment: .leading, spacing: 2) {
            Label(title, systemImage: weekly ? "calendar" : "clock")
                .font(.system(size: 11, weight: .semibold))
            Text(percentText(for: window))
                .font(.system(size: 23, weight: .bold, design: .rounded))
                .foregroundStyle(tint).monospacedDigit()
            ProgressView(value: Double(window?.remainingPercent ?? 0), total: 100).tint(store.state.isStale || (window?.remainingPercent ?? 0) < 20 ? tint : (weekly ? AuroraStyle.week : AuroraStyle.lagoon))
            HStack(spacing: 2) {
                if let reset = window?.resetDate {
                    Text(reset, style: .relative)
                    Text("后重置")
                } else {
                    Text(window.map { "已用 \($0.clampedUsedPercent)%" } ?? "暂无数据")
                }
            }.font(.system(size: 10.5, weight: .medium)).foregroundStyle(ink.opacity(0.82)).lineLimit(1).minimumScaleFactor(0.93)
        }
        .padding(.horizontal, 8).padding(.vertical, 5).frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white.opacity(dark ? 0.055 : 0.27), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(.white.opacity(dark ? 0.2 : 0.66), lineWidth: 0.65))
        .help(window.map { "已用 \($0.clampedUsedPercent)%" } ?? "暂无数据")
    }

    private var expandedCard: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                if let icon = BrandIcon.templateImage {
                    Image(nsImage: icon).renderingMode(.template).foregroundStyle(ink)
                }
                Text("Codex 剩余额度").font(.headline)
                Text(store.snapshot?.planType?.uppercased() ?? "CHATGPT")
                    .font(.caption2.bold()).padding(.horizontal, 7).padding(.vertical, 3)
                    .foregroundStyle(AuroraStyle.badgeInk).background(AuroraStyle.badge, in: Capsule())
            }
            HStack(spacing: 6) {
                quotaWindowRow(title: "5 小时额度", window: store.snapshot?.fiveHourWindow, weekly: false)
                quotaWindowRow(title: "周额度", window: store.snapshot?.weeklyWindow, weekly: true)
            }

            TokenUsageCard(store: store.tokens, mode: store.settings.tokenUsageDisplayMode)

            expandedTaskStatus

            HStack(spacing: 6) {
                Circle().fill(store.state.isStale || store.snapshot == nil ? Color.orange : AuroraStyle.lagoon).frame(width: 6, height: 6)
                Text(store.statusMessage)
                    .lineLimit(2)
                if store.isRefreshing { ProgressView().controlSize(.small) }
                Spacer(minLength: 4)
                Text("单击收起")
                    .foregroundStyle(.secondary)
            }
            .font(.system(size: 10.5))
            .foregroundStyle(store.state.isStale ? .orange : .secondary)
        }
        .padding(12)
        .frame(width: Self.expandedWidth)
        .fixedSize(horizontal: false, vertical: true)
        .foregroundStyle(ink)
        .background {
            ZStack {
                if !solid { MacGlassBackground(material: .popover) }
                glass.opacity(solid ? 1 : (dark ? 0.78 : 0.63))
                LinearGradient(colors: [AuroraStyle.ocean.opacity(0.16), .clear, AuroraStyle.lagoon.opacity(0.15)],
                               startPoint: .topTrailing, endPoint: .bottomLeading)
            }
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .allowsHitTesting(false)
        }
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous)
            .strokeBorder(.white.opacity(dark ? 0.22 : 0.84), lineWidth: 0.8))
    }

    private var compactTaskStatus: some View {
        ViewThatFits(in: .horizontal) {
            compactCounts(abbreviated: false).fixedSize()
            compactCounts(abbreviated: true)
        }
        .frame(height: 9)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(taskStatusAccessibilityText)
    }

    private func compactCounts(abbreviated: Bool) -> some View {
        HStack(spacing: 1) {
            if store.taskStatus.runningCount > 0 {
                compactStatusItem(
                    systemName: "bolt.fill",
                    count: store.taskStatus.runningCount,
                    abbreviated: abbreviated
                )
            }
            if store.taskStatus.waitingApprovalCount > 0 {
                compactStatusItem(
                    systemName: "hand.raised.fill",
                    count: store.taskStatus.waitingApprovalCount,
                    abbreviated: abbreviated
                )
            }
            if store.taskStatus.waitingInputCount > 0 {
                compactStatusItem(
                    systemName: "questionmark.bubble.fill",
                    count: store.taskStatus.waitingInputCount,
                    abbreviated: abbreviated
                )
            }
        }
    }

    private func compactStatusItem(systemName: String, count: Int, abbreviated: Bool) -> some View {
        HStack(spacing: 0.5) {
            Image(systemName: systemName)
                .font(.system(size: 5.5, weight: .bold))
            Text(abbreviated && count > 9 ? "+" : shortCount(count))
                .font(.system(size: 6.5, weight: .bold, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(ink)
    }

    private var expandedTaskStatus: some View {
        HStack(spacing: 5) {
            expandedStatusChip(
                title: "执行",
                systemName: "bolt.fill",
                count: store.taskStatus.runningCount,
                color: AuroraStyle.accent
            )
            expandedStatusChip(
                title: "待批准",
                systemName: "hand.raised.fill",
                count: store.taskStatus.waitingApprovalCount,
                color: .orange
            )
            expandedStatusChip(
                title: "待输入",
                systemName: "questionmark.bubble.fill",
                count: store.taskStatus.waitingInputCount,
                color: AuroraStyle.accent
            )
        }
    }

    private func expandedStatusChip(
        title: String,
        systemName: String,
        count: Int,
        color: Color
    ) -> some View {
        Button {
            CodexApplicationLauncher.activate()
        } label: {
            HStack(spacing: 3) {
                Image(systemName: systemName)
                    .font(.system(size: 9, weight: .semibold))
                Text(title)
                Spacer(minLength: 1)
                Text("\(count)")
                    .fontWeight(.semibold)
                    .monospacedDigit()
            }
            .font(.system(size: 10.5, weight: .medium)).lineLimit(1)
            .foregroundStyle(count > 0 ? color : ink.opacity(0.78))
            .padding(.horizontal, 5)
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(count > 0 ? color.opacity(0.12) : Color.white.opacity(dark ? 0.06 : 0.26))
            )
            .overlay {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .strokeBorder(Color.white.opacity(dark ? 0.2 : 0.65), lineWidth: 0.6)
            }
        }
        .buttonStyle(TaskStatusChipButtonStyle())
        .help("在 Codex 中查看\(title)任务")
        .accessibilityLabel("在 Codex 中查看\(title)任务，当前 \(count) 个")
    }

    private func shortCount(_ count: Int) -> String {
        count > 99 ? "99+" : "\(count)"
    }

    private var taskStatusAccessibilityText: String {
        "执行中 \(store.taskStatus.runningCount)，等待批准 \(store.taskStatus.waitingApprovalCount)，等待输入 \(store.taskStatus.waitingInputCount)"
    }

    private var petHelpText: String {
        let fiveHour = percentText(for: store.snapshot?.fiveHourWindow)
        let weekly = percentText(for: store.snapshot?.weeklyWindow)
        return "5 小时剩余 \(fiveHour)，周额度剩余 \(weekly)\n\(store.statusMessage)\n\(taskStatusAccessibilityText)"
    }

    private var compactRemainingPercent: Int? {
        let fiveHour = store.snapshot?.fiveHourWindow?.remainingPercent
        let weekly = store.snapshot?.weeklyWindow?.remainingPercent
        switch store.settings.compactQuotaDisplayMode {
        case .fiveHour:
            return fiveHour
        case .weekly:
            return weekly
        case .both:
            return [fiveHour, weekly].compactMap { $0 }.min()
        }
    }

    private var compactProgress: CGFloat {
        CGFloat(compactRemainingPercent ?? 0) / 100
    }

    private func percentText(for window: QuotaWindow?) -> String {
        window.map { "\($0.remainingPercent)%" } ?? "--"
    }


}

private struct TaskStatusChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.97 : 1)
            .brightness(configuration.isPressed ? -0.04 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
    }
}
