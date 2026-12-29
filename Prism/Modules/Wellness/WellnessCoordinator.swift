import AppKit
import CoreGraphics
import Foundation
import Observation
import SQLite3
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications

public struct AppUsageSummary: Identifiable, Sendable {
    public var id: String { bundleID }
    public let bundleID: String
    public let appName: String
    public let category: String
    public var totalSeconds: Double
}

public struct HourlyUsageBucket: Identifiable, Sendable {
    public var id: Int { hour }
    public let hour: Int
    public var minutes: Double
}

public struct DailyUsageBucket: Identifiable, Sendable {
    public var id: String { dateKey }
    public let dateKey: String
    public let shortLabel: String
    public let hours: Double
}

/// 100% offline event-driven Screen Time tracker, 30-second batched SQLite writer, Focus Pomodoro timer,
/// per-app daily time limit notifier, and dual-track (20-20-20 Micro + 45+5 Macro) Liquid Glass Break Reminder.
@MainActor
@Observable
public final class WellnessCoordinator {
    public static let shared = WellnessCoordinator()

    public enum BreakKind: Sendable {
        case micro
        case macro

        public var title: String {
            switch self {
            case .micro: return "20-20-20 护眼微休息"
            case .macro: return "深度起身放松长休息"
            }
        }

        public var subtitle: String {
            switch self {
            case .micro: return "请将视线移向 6 米（20 英尺）外的远处景物，放松睫状肌"
            case .macro: return "离开座位活动肩颈、补充水分，做几次深长平缓的腹式呼吸"
            }
        }
    }

    public enum ReportExportFormat: String, CaseIterable, Sendable {
        case csv = "CSV"
        case json = "JSON"
    }

    private struct BufferedBucketKey: Hashable {
        let dayKey: String
        let bundleID: String
        let hour: Int
    }

    private struct BufferedUsageEntry {
        var appName: String
        var category: String
        var seconds: Double
        var updatedAt: TimeInterval
    }

    public private(set) var todayTotalSeconds: Double = 0
    public private(set) var todayApps: [AppUsageSummary] = []
    public private(set) var todayHourly: [HourlyUsageBucket] = []
    public private(set) var weeklyDaily: [DailyUsageBucket] = []
    public private(set) var secondsUntilNextMicroBreak: Int = 20 * 60
    public private(set) var secondsUntilNextMacroBreak: Int = 45 * 60
    public private(set) var isOnBreak: Bool = false
    public private(set) var breakRemainingSeconds: Int = 0
    public private(set) var activeBreakKind: BreakKind = .micro

    // Focus Pomodoro State + Menu Bar Title Callback
    public private(set) var isPomodoroActive: Bool = false
    public private(set) var pomodoroRemainingSeconds: Int = 25 * 60
    public private(set) var completedPomodorosToday: Int = 0
    public private(set) var todayAppWindowSubtitles: [String: String] = [:]
    public var focusModeDeferBreaks: Bool = false
    public var onMenuBarTitleChanged: ((String?) -> Void)?

    private let db: PrismDatabase
    private var heartbeatTimer: DispatchSourceTimer?
    private var breakCountdownTask: Task<Void, Never>?
    private var pomodoroTask: Task<Void, Never>?
    private var preBreakPanel: LiquidGlassPanel?
    private var breakOverlayPanels: [LiquidGlassPanel] = []
    private var isScreenAsleep: Bool = false
    private var isScreenLocked: Bool = false
    private var preBreakShownForCurrentCycle: Bool = false
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObservers: [NSObjectProtocol] = []
    private var appLifecycleObservers: [NSObjectProtocol] = []
    private var alertedLimitsToday: Set<String> = []
    private var pendingBuffer: [BufferedBucketKey: BufferedUsageEntry] = [:]
    private var ticksSinceLastSQLiteFlush: Int = 0

    private static let meetingOrPresentationBundleIDs: Set<String> = [
        "us.zoom.xos",
        "com.microsoft.teams2",
        "com.microsoft.teams",
        "com.cisco.webexmeetingsapp",
        "com.apple.FaceTime",
        "com.apple.iWork.Keynote",
        "com.microsoft.Powerpoint",
        "com.tencent.meeting"
    ]

    public init(database: PrismDatabase = .shared) {
        self.db = database
        resetTimersFromSettings()
        reloadTodayStats()
        reloadWeeklyStats()
    }

    public func syncRunningState() {
        if PrismSettings.shared.isWellnessEnabled {
            startTracking()
        } else {
            flushPendingBufferToSQLite()
            stopTracking()
            stopFocusPomodoro()
            dismissAllBreakPanels()
        }
    }

    public func resetTimersFromSettings() {
        let s = PrismSettings.shared
        secondsUntilNextMicroBreak = max(s.microBreakIntervalMinutes, 1) * 60
        secondsUntilNextMacroBreak = max(s.macroBreakIntervalMinutes, 5) * 60
        preBreakShownForCurrentCycle = false
    }

    public func startTracking() {
        guard heartbeatTimer == nil else { return }

        let nc = NSWorkspace.shared.notificationCenter
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isScreenAsleep = true
                    self?.flushPendingBufferToSQLite()
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.screensDidWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isScreenAsleep = false }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isScreenAsleep = true
                    self?.flushPendingBufferToSQLite()
                }
            }
        )
        workspaceObservers.append(
            nc.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isScreenAsleep = false
                    self?.resetTimersFromSettings()
                }
            }
        )

        let dnc = DistributedNotificationCenter.default()
        distributedObservers.append(
            dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsLocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.isScreenLocked = true
                    self?.flushPendingBufferToSQLite()
                }
            }
        )
        distributedObservers.append(
            dnc.addObserver(forName: NSNotification.Name("com.apple.screenIsUnlocked"), object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.isScreenLocked = false }
            }
        )

        appLifecycleObservers.append(
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.flushPendingBufferToSQLite()
                }
            }
        )

        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + .seconds(5), repeating: .seconds(5), leeway: .seconds(1))
        timer.setEventHandler { [weak self] in
            MainActor.assumeIsolated {
                self?.processHeartbeat(intervalSeconds: 5)
            }
        }
        timer.resume()
        heartbeatTimer = timer
        reloadTodayStats()
        reloadWeeklyStats()
    }

    public func stopTracking() {
        flushPendingBufferToSQLite()
        heartbeatTimer?.cancel()
        heartbeatTimer = nil
        let nc = NSWorkspace.shared.notificationCenter
        for obs in workspaceObservers { nc.removeObserver(obs) }
        workspaceObservers.removeAll()
        let dnc = DistributedNotificationCenter.default()
        for obs in distributedObservers { dnc.removeObserver(obs) }
        distributedObservers.removeAll()
        for obs in appLifecycleObservers { NotificationCenter.default.removeObserver(obs) }
        appLifecycleObservers.removeAll()
    }

    // MARK: - Focus Pomodoro (Menu Bar Live Countdown)

    public func toggleFocusPomodoro(minutes: Int? = nil) {
        if isPomodoroActive {
            stopFocusPomodoro()
        } else {
            let mins = max(minutes ?? PrismSettings.shared.pomodoroDurationMinutes, 1)
            startFocusPomodoro(minutes: mins)
        }
    }

    public func startFocusPomodoro(minutes: Int) {
        Task { _ = await PermissionsCenter.shared.requestNotificationsExplicitly() }
        pomodoroTask?.cancel()
        isPomodoroActive = true
        pomodoroRemainingSeconds = max(minutes, 1) * 60
        publishPomodoroMenuBarBadge()

        pomodoroTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isPomodoroActive else { break }
                if self.pomodoroRemainingSeconds > 1 {
                    self.pomodoroRemainingSeconds -= 1
                    self.publishPomodoroMenuBarBadge()
                } else {
                    self.completedPomodorosToday += 1
                    self.stopFocusPomodoro()
                    NSSound(named: "Hero")?.play()
                    self.sendLocalNotification(
                        id: "prism.pomodoro.\(UUID().uuidString)",
                        title: "专注番茄钟已完成！",
                        body: "恭喜完成一轮深度专注，现在起身放松一下眼睛与肩颈吧。"
                    )
                    self.triggerBreakNow(kind: .macro)
                    break
                }
            }
        }
    }

    public func stopFocusPomodoro() {
        isPomodoroActive = false
        pomodoroTask?.cancel()
        pomodoroTask = nil
        onMenuBarTitleChanged?(nil)
    }

    private func publishPomodoroMenuBarBadge() {
        guard isPomodoroActive else {
            onMenuBarTitleChanged?(nil)
            return
        }
        let mm = pomodoroRemainingSeconds / 60
        let ss = pomodoroRemainingSeconds % 60
        onMenuBarTitleChanged?(String(format: "🍅%02d:%02d", mm, ss))
    }

    // MARK: - Heartbeat, 30s Batched SQLite Persistence & AFK Detection

    private func processHeartbeat(intervalSeconds: Int) {
        guard !isScreenAsleep, !isScreenLocked, !isOnBreak else { return }

        let idleSeconds = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .null)
        let threshold = Double(max(PrismSettings.shared.idleThresholdSeconds, 30))
        if idleSeconds >= threshold {
            flushPendingBufferToSQLite()
            if idleSeconds >= 300 {
                resetTimersFromSettings()
            }
            return
        }

        if let frontApp = NSWorkspace.shared.frontmostApplication,
           let bundleID = frontApp.bundleIdentifier {
            let name = frontApp.localizedName ?? bundleID
            let category = Self.classifyAppCategory(bundleID: bundleID, name: name)
            if PrismSettings.shared.wellnessTrackWindowDomainDetail,
               let winTitle = Self.readFrontmostWindowSubtitle(pid: frontApp.processIdentifier) {
                todayAppWindowSubtitles[bundleID] = winTitle
            }
            recordActiveUsage(
                bundleID: bundleID,
                appName: name,
                category: category,
                deltaSeconds: Double(intervalSeconds),
                flushImmediately: false
            )
            checkAppDailyLimitIfNeeded(bundleID: bundleID, appName: name)
        }

        ticksSinceLastSQLiteFlush += 1
        if ticksSinceLastSQLiteFlush >= 6 { // 6 * 5s = 30s batched SQLite flush (cuts disk writes by >83%)
            flushPendingBufferToSQLite()
        }

        if isSmartDNDActive() {
            return
        }

        secondsUntilNextMicroBreak = max(secondsUntilNextMicroBreak - intervalSeconds, 0)
        secondsUntilNextMacroBreak = max(secondsUntilNextMacroBreak - intervalSeconds, 0)

        let nextDue = min(secondsUntilNextMicroBreak, secondsUntilNextMacroBreak)
        if nextDue <= 30 && nextDue > 0 && !preBreakShownForCurrentCycle {
            preBreakShownForCurrentCycle = true
            let upcomingKind: BreakKind = (secondsUntilNextMacroBreak <= 30) ? .macro : .micro
            presentPreBreakCapsule(kind: upcomingKind, secondsLeft: nextDue)
        }

        if secondsUntilNextMacroBreak == 0 {
            triggerBreakNow(kind: .macro)
        } else if secondsUntilNextMicroBreak == 0 {
            triggerBreakNow(kind: .micro)
        }
    }

    private static func readFrontmostWindowSubtitle(pid: pid_t) -> String? {
        guard let infoList = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        for info in infoList {
            guard let ownerPID = info[kCGWindowOwnerPID as String] as? pid_t,
                  ownerPID == pid,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0,
                  let rawTitle = info[kCGWindowName as String] as? String else {
                continue
            }
            let trimmed = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return String(trimmed.prefix(56))
            }
        }
        return nil
    }

    private func isSmartDNDActive() -> Bool {
        if focusModeDeferBreaks || ScreenRecorderEngine.shared.isRecording {
            return true
        }
        if PrismSettings.shared.autoDeferBreaksDuringMeetings,
           let frontBundle = NSWorkspace.shared.frontmostApplication?.bundleIdentifier,
           Self.meetingOrPresentationBundleIDs.contains(frontBundle) {
            return true
        }
        return false
    }

    private func checkAppDailyLimitIfNeeded(bundleID: String, appName: String) {
        guard let limitMins = PrismSettings.shared.appDailyLimitMinutes[bundleID], limitMins > 0 else { return }
        let dayKey = "\(Self.dayKeyString(for: Date())):\(bundleID)"
        guard !alertedLimitsToday.contains(dayKey) else { return }
        if let summary = todayApps.first(where: { $0.bundleID == bundleID }),
           summary.totalSeconds >= Double(limitMins * 60) {
            alertedLimitsToday.insert(dayKey)
            sendLocalNotification(
                id: dayKey,
                title: "Prism 应用时长限额提醒",
                body: "「\(appName)」今日活跃使用已达到 \(limitMins) 分钟限额，请注意劳逸结合。"
            )
        }
    }

    private func sendLocalNotification(id: String, title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        let req = UNNotificationRequest(identifier: id, content: content, trigger: nil)
        UNUserNotificationCenter.current().add(req)
    }

    public func reloadWeeklyStats(referenceDate: Date = Date()) {
        flushPendingBufferToSQLite()
        let cal = Calendar.current
        let shortFmt = DateFormatter()
        shortFmt.dateFormat = "MM/dd"

        var buckets: [DailyUsageBucket] = []
        for offset in stride(from: -6, through: 0, by: 1) {
            guard let day = cal.date(byAdding: .day, value: offset, to: referenceDate) else { continue }
            let key = Self.dayKeyString(for: day)
            var totalSec: Double = 0
            db.withConnection { conn in
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(conn, "SELECT SUM(duration_seconds) FROM screen_time_sessions WHERE day_key = ?;", -1, &stmt, nil) == SQLITE_OK {
                    sqlite3_bind_text(stmt, 1, (key as NSString).utf8String, -1, nil)
                    if sqlite3_step(stmt) == SQLITE_ROW {
                        totalSec = sqlite3_column_double(stmt, 0)
                    }
                }
                sqlite3_finalize(stmt)
            }
            buckets.append(DailyUsageBucket(dateKey: key, shortLabel: shortFmt.string(from: day), hours: totalSec / 3600.0))
        }
        weeklyDaily = buckets
    }

    // MARK: - Local CSV / JSON Report Exporter

    public func exportUsageReport(format: ReportExportFormat) {
        flushPendingBufferToSQLite()
        let save = NSSavePanel()
        save.nameFieldStringValue = "Prism-ScreenTime-\(Self.dayKeyString(for: Date())).\(format.rawValue.lowercased())"
        guard save.runModal() == .OK, let outURL = save.url else { return }

        struct SessionRow: Codable {
            let day: String
            let hour: Int
            let bundleID: String
            let appName: String
            let category: String
            let durationSeconds: Double
        }

        var rows: [SessionRow] = []
        db.withConnection { conn in
            let sql = """
            SELECT day_key, hour_bucket, bundle_id, app_name, category, duration_seconds
            FROM screen_time_sessions
            ORDER BY day_key DESC, hour_bucket ASC, duration_seconds DESC
            LIMIT 5000;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let day = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                    let hr = Int(sqlite3_column_int(stmt, 1))
                    let bid = sqlite3_column_text(stmt, 2).map { String(cString: $0) } ?? ""
                    let name = sqlite3_column_text(stmt, 3).map { String(cString: $0) } ?? ""
                    let cat = sqlite3_column_text(stmt, 4).map { String(cString: $0) } ?? ""
                    let secs = sqlite3_column_double(stmt, 5)
                    rows.append(SessionRow(day: day, hour: hr, bundleID: bid, appName: name, category: cat, durationSeconds: secs))
                }
            }
            sqlite3_finalize(stmt)
        }

        switch format {
        case .csv:
            var lines = ["day,hour,bundle_id,app_name,category,duration_seconds"]
            for r in rows {
                let safeName = r.appName.replacingOccurrences(of: "\"", with: "\"\"")
                lines.append("\(r.day),\(r.hour),\"\(r.bundleID)\",\"\(safeName)\",\"\(r.category)\",\(Int(r.durationSeconds))")
            }
            try? lines.joined(separator: "\n").data(using: .utf8)?.write(to: outURL, options: .atomic)
        case .json:
            let enc = JSONEncoder()
            enc.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? enc.encode(rows) {
                try? data.write(to: outURL, options: .atomic)
            }
        }
        NSWorkspace.shared.activateFileViewerSelecting([outURL])
    }

    // MARK: - Break Presentation (Pre-Break Capsule & Multi-Monitor Liquid Glass Overlay)

    public func snoozeBreak(minutes: Int = 5) {
        let extra = minutes * 60
        secondsUntilNextMicroBreak = max(secondsUntilNextMicroBreak, extra)
        secondsUntilNextMacroBreak = max(secondsUntilNextMacroBreak, extra)
        preBreakShownForCurrentCycle = false
        dismissAllBreakPanels()
    }

    public func skipCurrentBreak() {
        isOnBreak = false
        breakCountdownTask?.cancel()
        dismissAllBreakPanels()
        if activeBreakKind == .macro {
            resetTimersFromSettings()
        } else {
            secondsUntilNextMicroBreak = max(PrismSettings.shared.microBreakIntervalMinutes, 1) * 60
            preBreakShownForCurrentCycle = false
        }
    }

    public func triggerBreakNow(kind: BreakKind) {
        flushPendingBufferToSQLite()
        dismissAllBreakPanels()
        activeBreakKind = kind
        isOnBreak = true
        let s = PrismSettings.shared
        breakRemainingSeconds = (kind == .macro)
            ? max(s.macroBreakDurationMinutes, 1) * 60
            : max(s.microBreakDurationSeconds, 10)

        for screen in NSScreen.screens {
            let panel = LiquidGlassPanel(
                contentRect: screen.frame,
                cornerRadius: 0,
                glassStyle: .regular,
                activatesApp: false,
                level: .screenSaver
            ) {
                BreakFullscreenOverlayView(
                    onSkip: { [weak self] in
                        self?.skipCurrentBreak()
                    },
                    onSnooze: { [weak self] in
                        self?.isOnBreak = false
                        self?.snoozeBreak(minutes: 5)
                    }
                )
            }
            breakOverlayPanels.append(panel)
            panel.orderFrontRegardless()
        }

        breakCountdownTask?.cancel()
        breakCountdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard let self, self.isOnBreak else { break }
                if self.breakRemainingSeconds > 1 {
                    self.breakRemainingSeconds -= 1
                } else {
                    NSSound(named: "Glass")?.play()
                    self.skipCurrentBreak()
                    break
                }
            }
        }
    }

    private func presentPreBreakCapsule(kind: BreakKind, secondsLeft: Int) {
        preBreakPanel?.close()
        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1280, height: 800)
        let rect = NSRect(x: screen.midX - 210, y: screen.maxY - 66, width: 420, height: 50)

        let panel = LiquidGlassPanel(
            contentRect: rect,
            cornerRadius: 25,
            glassStyle: .clear,
            activatesApp: false,
            level: .statusBar
        ) {
            HStack(spacing: 12) {
                Image(systemName: "eye.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.cyan)
                Text("\(secondsLeft) 秒后进入\(kind.title)")
                    .font(.subheadline.weight(.medium))
                Spacer()
                Button("推迟 5m") { [weak self] in
                    self?.snoozeBreak(minutes: 5)
                }
                .buttonStyle(.glass)
                .controlSize(.small)

                Button("立即休息") { [weak self] in
                    self?.triggerBreakNow(kind: kind)
                }
                .buttonStyle(.glassProminent)
                .controlSize(.small)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
        }
        preBreakPanel = panel
        panel.orderFrontRegardless()
    }

    private func dismissAllBreakPanels() {
        preBreakPanel?.close()
        preBreakPanel = nil
        for p in breakOverlayPanels {
            p.close()
        }
        breakOverlayPanels.removeAll()
    }

    // MARK: - SQLite Screen Time Storage (With In-Memory Buffer + 30s Batched Commit)

    public static func classifyAppCategory(bundleID: String, name: String) -> String {
        let lower = bundleID.lowercased()
        if lower.contains("xcode") || lower.contains("terminal") || lower.contains("iterm") || lower.contains("vscode") || lower.contains("cursor") || lower.contains("jetbrains") {
            return "开发与工程"
        }
        if lower.contains("safari") || lower.contains("chrome") || lower.contains("arc") || lower.contains("firefox") {
            return "网页与检索"
        }
        if lower.contains("figma") || lower.contains("sketch") || lower.contains("pages") || lower.contains("word") || lower.contains("obsidian") || lower.contains("notion") {
            return "文档与设计"
        }
        if lower.contains("wechat") || lower.contains("slack") || lower.contains("discord") || lower.contains("telegram") || lower.contains("mail") {
            return "沟通与协作"
        }
        if lower.contains("music") || lower.contains("spotify") || lower.contains("tv") || lower.contains("iina") {
            return "影音与娱乐"
        }
        return "系统与效率"
    }

    public func recordActiveUsage(
        bundleID: String,
        appName: String,
        category: String,
        deltaSeconds: Double,
        date: Date = Date(),
        flushImmediately: Bool = true
    ) {
        let dayKey = Self.dayKeyString(for: date)
        let hour = Calendar.current.component(.hour, from: date)
        let now = date.timeIntervalSince1970
        let key = BufferedBucketKey(dayKey: dayKey, bundleID: bundleID, hour: hour)

        if var existing = pendingBuffer[key] {
            existing.seconds += deltaSeconds
            existing.appName = appName
            existing.updatedAt = now
            pendingBuffer[key] = existing
        } else {
            pendingBuffer[key] = BufferedUsageEntry(
                appName: appName,
                category: category,
                seconds: deltaSeconds,
                updatedAt: now
            )
        }

        if flushImmediately {
            flushPendingBufferToSQLite(referenceDate: date)
        } else {
            applyInMemoryIncrement(bundleID: bundleID, appName: appName, category: category, hour: hour, deltaSeconds: deltaSeconds)
        }
    }

    private func applyInMemoryIncrement(bundleID: String, appName: String, category: String, hour: Int, deltaSeconds: Double) {
        todayTotalSeconds += deltaSeconds
        if let idx = todayApps.firstIndex(where: { $0.bundleID == bundleID }) {
            todayApps[idx].totalSeconds += deltaSeconds
            todayApps.sort { $0.totalSeconds > $1.totalSeconds }
        } else {
            todayApps.append(AppUsageSummary(bundleID: bundleID, appName: appName, category: category, totalSeconds: deltaSeconds))
            todayApps.sort { $0.totalSeconds > $1.totalSeconds }
        }
        if todayHourly.indices.contains(hour) {
            todayHourly[hour].minutes += deltaSeconds / 60.0
        }
    }

    public func flushPendingBufferToSQLite(referenceDate: Date = Date()) {
        ticksSinceLastSQLiteFlush = 0
        guard !pendingBuffer.isEmpty else { return }
        let snapshot = pendingBuffer
        pendingBuffer.removeAll()

        db.withConnection { conn in
            sqlite3_exec(conn, "BEGIN TRANSACTION;", nil, nil, nil)
            let sql = """
            INSERT INTO screen_time_sessions (day_key, bundle_id, app_name, category, duration_seconds, hour_bucket, updated_at)
            VALUES (?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(day_key, bundle_id, hour_bucket)
            DO UPDATE SET duration_seconds = duration_seconds + excluded.duration_seconds,
                          app_name = excluded.app_name,
                          updated_at = excluded.updated_at;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(conn, sql, -1, &stmt, nil) == SQLITE_OK {
                for (key, val) in snapshot {
                    sqlite3_reset(stmt)
                    sqlite3_bind_text(stmt, 1, (key.dayKey as NSString).utf8String, -1, nil)
                    sqlite3_bind_text(stmt, 2, (key.bundleID as NSString).utf8String, -1, nil)
                    sqlite3_bind_text(stmt, 3, (val.appName as NSString).utf8String, -1, nil)
                    sqlite3_bind_text(stmt, 4, (val.category as NSString).utf8String, -1, nil)
                    sqlite3_bind_double(stmt, 5, val.seconds)
                    sqlite3_bind_int(stmt, 6, Int32(key.hour))
                    sqlite3_bind_double(stmt, 7, val.updatedAt)
                    sqlite3_step(stmt)
                }
            }
            sqlite3_finalize(stmt)
            sqlite3_exec(conn, "COMMIT;", nil, nil, nil)
        }
        reloadTodayStats(for: referenceDate, flushFirst: false)
    }

    public func reloadTodayStats(for date: Date = Date(), flushFirst: Bool = true) {
        if flushFirst && !pendingBuffer.isEmpty {
            flushPendingBufferToSQLite(referenceDate: date)
            return
        }
        let dayKey = Self.dayKeyString(for: date)
        var apps: [AppUsageSummary] = []
        var hourlyMap = [Int: Double]()

        db.withConnection { conn in
            var stmt1: OpaquePointer?
            let sqlApps = """
            SELECT bundle_id, app_name, category, SUM(duration_seconds) AS total
            FROM screen_time_sessions
            WHERE day_key = ?
            GROUP BY bundle_id
            ORDER BY total DESC;
            """
            if sqlite3_prepare_v2(conn, sqlApps, -1, &stmt1, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt1, 1, (dayKey as NSString).utf8String, -1, nil)
                while sqlite3_step(stmt1) == SQLITE_ROW {
                    let bid = sqlite3_column_text(stmt1, 0).map { String(cString: $0) } ?? ""
                    let name = sqlite3_column_text(stmt1, 1).map { String(cString: $0) } ?? bid
                    let cat = sqlite3_column_text(stmt1, 2).map { String(cString: $0) } ?? "其他"
                    let total = sqlite3_column_double(stmt1, 3)
                    apps.append(AppUsageSummary(bundleID: bid, appName: name, category: cat, totalSeconds: total))
                }
            }
            sqlite3_finalize(stmt1)

            var stmt2: OpaquePointer?
            let sqlHours = """
            SELECT hour_bucket, SUM(duration_seconds)
            FROM screen_time_sessions
            WHERE day_key = ?
            GROUP BY hour_bucket;
            """
            if sqlite3_prepare_v2(conn, sqlHours, -1, &stmt2, nil) == SQLITE_OK {
                sqlite3_bind_text(stmt2, 1, (dayKey as NSString).utf8String, -1, nil)
                while sqlite3_step(stmt2) == SQLITE_ROW {
                    let hr = Int(sqlite3_column_int(stmt2, 0))
                    let secs = sqlite3_column_double(stmt2, 1)
                    hourlyMap[hr] = secs / 60.0
                }
            }
            sqlite3_finalize(stmt2)
        }

        todayApps = apps
        todayTotalSeconds = apps.reduce(0) { $0 + $1.totalSeconds }
        todayHourly = (0..<24).map { hr in
            HourlyUsageBucket(hour: hr, minutes: hourlyMap[hr] ?? 0)
        }
    }

    public static func dayKeyString(for date: Date) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    public static func formatDuration(_ seconds: Double) -> String {
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        if h > 0 {
            return "\(h)小时 \(m)分"
        }
        return "\(max(m, 1))分钟"
    }
}

// MARK: - Fullscreen Liquid Glass Breathing Break Overlay (Respecting Reduce Motion)

private struct BreakFullscreenOverlayView: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let wellness = WellnessCoordinator.shared
    private let settings = PrismSettings.shared
    let onSkip: () -> Void
    let onSnooze: () -> Void

    @State private var breatheExpanded = false

    var body: some View {
        VStack(spacing: 28) {
            Text(Date(), style: .time)
                .font(.system(size: 22, weight: .medium, design: .rounded))
                .foregroundStyle(.secondary)

            ZStack {
                Circle()
                    .fill(Color.cyan.opacity(0.22))
                    .frame(width: 210, height: 210)
                    .scaleEffect(reduceMotion ? 1.0 : (breatheExpanded ? 1.18 : 0.84))
                    .animation(
                        reduceMotion ? nil : .easeInOut(duration: 4.0).repeatForever(autoreverses: true),
                        value: breatheExpanded
                    )

                VStack(spacing: 6) {
                    Image(systemName: "leaf.fill")
                        .font(.title)
                        .foregroundStyle(.cyan)
                    Text(String(format: "%02d:%02d", wellness.breakRemainingSeconds / 60, wellness.breakRemainingSeconds % 60))
                        .font(.system(size: 46, weight: .bold, design: .rounded).monospacedDigit())
                }
            }

            VStack(spacing: 8) {
                Text(wellness.activeBreakKind.title)
                    .font(.largeTitle.bold())
                Text(wellness.activeBreakKind.subtitle)
                    .font(.title3)
                    .foregroundStyle(.secondary)
            }

            GlassEffectContainer(spacing: 14) {
                if settings.strictBreakMode && strictCooldownRemaining > 0 {
                    Text("严格自律模式 · 请闭目远眺 \(strictCooldownRemaining) 秒后可应急推迟")
                        .font(.subheadline.weight(.medium).monospacedDigit())
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                        .prismClearGlassCapsule()
                } else {
                    HStack(spacing: 14) {
                        Button("推迟 5 分钟", action: onSnooze)
                            .buttonStyle(.glass)
                            .controlSize(.large)

                        if !settings.strictBreakMode {
                            Button("结束休息", action: onSkip)
                                .buttonStyle(.glassProminent)
                                .controlSize(.large)
                        }
                    }
                }
            }
        }
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task {
            if settings.strictBreakMode {
                strictCooldownRemaining = 10
                while strictCooldownRemaining > 0 && !Task.isCancelled {
                    try? await Task.sleep(for: .seconds(1))
                    strictCooldownRemaining = max(strictCooldownRemaining - 1, 0)
                }
            }
        }
        .onAppear {
            if !reduceMotion {
                breatheExpanded = true
            }
        }
    }

    @State private var strictCooldownRemaining: Int = 0
}
