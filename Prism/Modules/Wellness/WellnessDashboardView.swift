import Charts
import SwiftUI

/// Native `Swift Charts` Screen Time Analytics, Per-App Daily Time Limit Manager,
/// Focus Pomodoro Controller & Eye-Care Break Schedule Dashboard.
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
            VStack(alignment: .leading, spacing: 18) {
                topSummaryCards

                pomodoroAndExportBar

                HStack(alignment: .top, spacing: 16) {
                    hourlyChartCard
                    categoryChartCard
                }

                HStack(alignment: .top, spacing: 16) {
                    appRankingAndLimitsCard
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
        HStack(spacing: 14) {
            metricCard(
                title: "今日活跃用屏",
                value: WellnessCoordinator.formatDuration(wellness.todayTotalSeconds),
                subtitle: "30 秒低功耗批处理落盘 · 锁屏休眠自动停表",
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
                title: "下次 45+5 长休息",
                value: String(format: "%02d:%02d", wellness.secondsUntilNextMacroBreak / 60, wellness.secondsUntilNextMacroBreak % 60),
                subtitle: "录屏与全屏会议演示时自动顺延",
                icon: "figure.walk",
                tint: .indigo
            )
        }
    }

    private var pomodoroAndExportBar: some View {
        HStack(spacing: 14) {
            Image(systemName: wellness.isPomodoroActive ? "flame.fill" : "timer")
                .font(.title2)
                .foregroundStyle(wellness.isPomodoroActive ? .orange : .cyan)

            VStack(alignment: .leading, spacing: 2) {
                Text(
                    wellness.isPomodoroActive
                        ? "专注番茄钟进行中：\(String(format: "%02d:%02d", wellness.pomodoroRemainingSeconds / 60, wellness.pomodoroRemainingSeconds % 60))（已在顶部菜单栏实时显示）"
                        : "专注番茄钟（开启后在 macOS 顶部菜单栏显示实时倒计时）"
                )
                .font(.subheadline.weight(.semibold))
                Text("今日已完成 \(wellness.completedPomodorosToday) 个番茄钟 · 专注结束后自动衔接放松长休息")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Spacer()

            if !wellness.isPomodoroActive {
                Stepper("时长 \(settings.pomodoroDurationMinutes)m", value: $settings.pomodoroDurationMinutes, in: 10...90, step: 5)
                    .font(.caption.monospacedDigit())
                    .frame(width: 125)
            }

            Button(wellness.isPomodoroActive ? "结束番茄钟" : "开启专注番茄钟") {
                wellness.toggleFocusPomodoro()
            }
            .buttonStyle(.glassProminent)
            .tint(wellness.isPomodoroActive ? .orange : .accentColor)

            Menu("导出本地报表") {
                Button("导出 CSV 报表...") {
                    wellness.exportUsageReport(format: .csv)
                }
                Button("导出 JSON 报表...") {
                    wellness.exportUsageReport(format: .json)
                }
            }
            .controlSize(.small)
        }
        .padding(16)
        .prismGlassCard(cornerRadius: 18)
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
                .frame(height: 185)
            } else {
                Chart(wellness.todayHourly) { bucket in
                    BarMark(
                        x: .value("小时", "\(bucket.hour)时"),
                        y: .value("分钟", bucket.minutes)
                    )
                    .foregroundStyle(Color.cyan.gradient)
                    .cornerRadius(4)
                }
                .frame(height: 185)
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
                    .frame(height: 185)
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
                .frame(height: 185)
            }
        }
        .padding(16)
        .frame(width: 290)
        .prismGlassCard(cornerRadius: 18)
    }

    // MARK: - Per-App Ranking & Daily Time Limit Controls

    private var appRankingAndLimitsCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("活跃应用排行与每日时长限额提醒")
                    .font(.headline)
                Spacer()
                Text("达限时自动发送系统通知")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }

            if wellness.todayApps.isEmpty {
                Text("开始日常使用 Mac 后，此处将实时累积各应用活跃时长，并支持按应用单独设置每日时长上限。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 20)
            } else {
                ForEach(wellness.todayApps.prefix(10)) { app in
                    let limitMins = settings.appDailyLimitMinutes[app.bundleID] ?? 0
                    let usedMins = app.totalSeconds / 60.0
                    let ratio = limitMins > 0 ? min(usedMins / Double(limitMins), 1.0) : 0.0

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(app.appName)
                                    .font(.subheadline.weight(.medium))
                                if settings.wellnessTrackWindowDomainDetail,
                                   let sub = wellness.todayAppWindowSubtitles[app.bundleID],
                                   !sub.isEmpty {
                                    Text("\(app.category) · \(sub)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                } else {
                                    Text(app.category)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }

                            Spacer()

                            Text(WellnessCoordinator.formatDuration(app.totalSeconds))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(ratio >= 1.0 ? .orange : .secondary)

                            Menu(limitMins > 0 ? "限额 \(limitMins)m" : "设限额") {
                                Button("不限制") {
                                    settings.appDailyLimitMinutes.removeValue(forKey: app.bundleID)
                                }
                                Divider()
                                ForEach([15, 30, 60, 90, 120, 180, 240], id: \.self) { mins in
                                    Button("每日上限 \(mins) 分钟") {
                                        settings.appDailyLimitMinutes[app.bundleID] = mins
                                        Task { _ = await PermissionsCenter.shared.requestNotificationsExplicitly() }
                                    }
                                }
                            }
                            .controlSize(.mini)
                            .frame(width: 82)
                        }

                        if limitMins > 0 {
                            ProgressView(value: ratio)
                                .tint(ratio >= 1.0 ? .orange : .cyan)
                        }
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
                "20-20-20 护眼间隔：每 \(settings.microBreakIntervalMinutes) 分钟",
                value: $settings.microBreakIntervalMinutes,
                in: 5...90,
                step: 5
            )
            .onChange(of: settings.microBreakIntervalMinutes) { _, _ in
                wellness.resetTimersFromSettings()
            }

            Stepper(
                "护眼微休息时长：\(settings.microBreakDurationSeconds) 秒",
                value: $settings.microBreakDurationSeconds,
                in: 10...120,
                step: 5
            )

            Stepper(
                "长休息周期：每 \(settings.macroBreakIntervalMinutes) 分钟",
                value: $settings.macroBreakIntervalMinutes,
                in: 25...180,
                step: 5
            )
            .onChange(of: settings.macroBreakIntervalMinutes) { _, _ in
                wellness.resetTimersFromSettings()
            }

            Stepper(
                "长休息放松时长：\(settings.macroBreakDurationMinutes) 分钟",
                value: $settings.macroBreakDurationMinutes,
                in: 1...20
            )

            Toggle("会议、录屏与全屏演示时自动顺延休息", isOn: $settings.autoDeferBreaksDuringMeetings)
                .font(.subheadline)

            Toggle("严格自律模式（前 10 秒锁定遮罩并隐藏跳过按钮）", isOn: $settings.strictBreakMode)
                .font(.subheadline)

            Toggle("细分记录前台窗口/项目/网页子标题（仅本机内存）", isOn: $settings.wellnessTrackWindowDomainDetail)
                .font(.subheadline)

            GlassEffectContainer(spacing: 10) {
                HStack(spacing: 10) {
                    Button("立即微休息") {
                        wellness.triggerBreakNow(kind: .micro)
                    }
                    .buttonStyle(.glassProminent)

                    Button("立即长休息") {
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
