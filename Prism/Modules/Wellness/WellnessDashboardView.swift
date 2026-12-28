import Charts
import SwiftUI

/// Native `Swift Charts` Screen Time Analytics & Eye-Care Break Schedule Dashboard.
public struct WellnessDashboardView: View {
    private let wellness = WellnessCoordinator.shared
    @Bindable private var settings = PrismSettings.shared
    @State private var showWeeklyChart: Bool = false

    public init() {}

    private var categoryBreakdown: [(category: String, minutes: Double)] {
        var dict: [String: Double] = [:]
        for app in wellness.todayApps {
            dict[app.category, default: 0] += app.totalSeconds / 60.0
        }
        return dict.map { ($0.key, $0.value) }.sorted { $0.minutes > $1.minutes }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                topSummaryCards

                HStack(alignment: .top, spacing: 16) {
                    hourlyChartCard
                    categoryChartCard
                }

                HStack(alignment: .top, spacing: 16) {
                    appRankingCard
                    breakRuleConfigCard
                }
            }
            .padding(22)
        }
        .onAppear {
            wellness.reloadTodayStats()
            wellness.reloadWeeklyStats()
        }
    }

    private var topSummaryCards: some View {
        HStack(spacing: 16) {
            metricCard(
                title: "今日活跃用屏",
                value: WellnessCoordinator.formatDuration(wellness.todayTotalSeconds),
                subtitle: "100% 本地离线统计 · 空闲/锁屏/睡眠自动暂停",
                icon: "desktopcomputer",
                tint: .cyan
            )

            metricCard(
                title: "下次 20-20-20 护眼",
                value: String(format: "%02d:%02d", wellness.secondsUntilNextMicroBreak / 60, wellness.secondsUntilNextMicroBreak % 60),
                subtitle: "每 \(settings.microBreakIntervalMinutes) 分钟远眺 \(settings.microBreakDurationSeconds) 秒",
                icon: "eye.fill",
                tint: .green
            )

            metricCard(
                title: "下次长休息放松",
                value: String(format: "%02d:%02d", wellness.secondsUntilNextMacroBreak / 60, wellness.secondsUntilNextMacroBreak % 60),
                subtitle: "录屏与全屏会议演示时自动顺延",
                icon: "figure.walk",
                tint: .indigo
            )
        }
    }

    private func metricCard(title: String, value: String, subtitle: String, icon: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: icon)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(tint)
                Spacer()
            }
            Text(value)
                .font(.system(size: 28, weight: .bold, design: .rounded).monospacedDigit())
            Text(subtitle)
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .prismGlassCard(cornerRadius: 18, tint: tint.opacity(0.2))
    }

    private var hourlyChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(showWeeklyChart ? "近 7 天用屏趋势（小时）" : "今日分时段专注分布（分钟）")
                    .font(.headline)
                Spacer()
                Picker("", selection: $showWeeklyChart) {
                    Text("日视图").tag(false)
                    Text("周视图").tag(true)
                }
                .pickerStyle(.segmented)
                .frame(width: 130)
            }

            if showWeeklyChart {
                Chart(wellness.weeklyDaily) { day in
                    BarMark(
                        x: .value("日期", day.shortLabel),
                        y: .value("小时", day.hours)
                    )
                    .foregroundStyle(Color.indigo.gradient)
                    .cornerRadius(5)
                }
                .frame(height: 190)
            } else {
                Chart(wellness.todayHourly) { bucket in
                    BarMark(
                        x: .value("小时", "\(bucket.hour)时"),
                        y: .value("分钟", bucket.minutes)
                    )
                    .foregroundStyle(Color.cyan.gradient)
                    .cornerRadius(4)
                }
                .frame(height: 190)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity)
        .prismGlassCard(cornerRadius: 18)
    }

    private var categoryChartCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("应用类别占比")
                .font(.headline)

            if categoryBreakdown.isEmpty {
                ContentUnavailableView("暂无今日统计", systemImage: "chart.pie")
                    .frame(height: 190)
            } else {
                Chart(categoryBreakdown, id: \.category) { item in
                    SectorMark(
                        angle: .value("时长", max(item.minutes, 0.1)),
                        innerRadius: .ratio(0.55),
                        angularInset: 1.5
                    )
                    .foregroundStyle(by: .value("类别", item.category))
                    .cornerRadius(4)
                }
                .frame(height: 190)
            }
        }
        .padding(16)
        .frame(width: 290)
        .prismGlassCard(cornerRadius: 18)
    }

    private var appRankingCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("活跃应用排行")
                .font(.headline)

            if wellness.todayApps.isEmpty {
                Text("开始日常使用 Mac 后，此处将实时累积各应用活跃时长。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 20)
            } else {
                ForEach(wellness.todayApps.prefix(8)) { app in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(app.appName)
                                .font(.subheadline.weight(.medium))
                            Text(app.category)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(WellnessCoordinator.formatDuration(app.totalSeconds))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .prismGlassCard(cornerRadius: 18)
    }

    private var breakRuleConfigCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("护眼与休息提醒策略")
                .font(.headline)

            Stepper(
                "微休息间隔：每 \(settings.microBreakIntervalMinutes) 分钟",
                value: $settings.microBreakIntervalMinutes,
                in: 5...90,
                step: 5
            )
            .onChange(of: settings.microBreakIntervalMinutes) { _, _ in
                wellness.resetTimersFromSettings()
            }

            Stepper(
                "微休息时长：\(settings.microBreakDurationSeconds) 秒",
                value: $settings.microBreakDurationSeconds,
                in: 10...120,
                step: 5
            )

            Stepper(
                "长休息间隔：每 \(settings.macroBreakIntervalMinutes) 分钟",
                value: $settings.macroBreakIntervalMinutes,
                in: 25...180,
                step: 5
            )
            .onChange(of: settings.macroBreakIntervalMinutes) { _, _ in
                wellness.resetTimersFromSettings()
            }

            Stepper(
                "长休息时长：\(settings.macroBreakDurationMinutes) 分钟",
                value: $settings.macroBreakDurationMinutes,
                in: 1...20
            )

            Toggle("严格自律模式（休息期间隐藏跳过按钮）", isOn: $settings.strictBreakMode)
                .font(.subheadline)

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("立即体验微休息") {
                        wellness.triggerBreakNow(kind: .micro)
                    }
                    .buttonStyle(.glassProminent)

                    Button("立即体验长休息") {
                        wellness.triggerBreakNow(kind: .macro)
                    }
                    .buttonStyle(.glass)

                    Button("重置计时") {
                        wellness.resetTimersFromSettings()
                    }
                    .buttonStyle(.glass)
                }
            }
            .padding(.top, 4)
        }
        .padding(16)
        .frame(width: 360, alignment: .leading)
        .prismGlassCard(cornerRadius: 18)
    }
}
