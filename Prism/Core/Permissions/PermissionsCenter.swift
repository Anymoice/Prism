import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Observation
import ScreenCaptureKit
import UserNotifications

/// On-demand macOS TCC permission checker, live ScreenCaptureKit prober, & System Settings router.
///
/// Why this avoids the notorious macOS "already granted in System Settings but keeps prompting" loop:
/// 1. `CGPreflightScreenCaptureAccess()` caches `false` for the entire process lifetime on macOS 15/26,
///    even after the user enables the toggle in System Settings. We therefore probe `SCShareableContent`
///    directly as the live source of truth and never hard-block capture on `CGPreflightScreenCaptureAccess()`.
/// 2. Ad-hoc signed self-use builds change CDHash across versions, leaving stale TCC entries bound to
///    an older `Prism.app`. We provide a 1-click `resetStaleTCCAndRelaunch()` helper via `/usr/bin/tccutil`.
@MainActor
@Observable
public final class PermissionsCenter {
    public static let shared = PermissionsCenter()

    public private(set) var hasScreenCapture: Bool = false
    public private(set) var hasAccessibility: Bool = false
    public private(set) var hasInputMonitoring: Bool = false
    public private(set) var hasMicrophone: Bool = false
    public private(set) var hasCamera: Bool = false
    public private(set) var hasNotifications: Bool = false
    public private(set) var lastStatusNote: String?

    private var activeObserver: NSObjectProtocol?

    private init() {
        refreshStatuses()
        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                self?.refreshStatuses()
                await self?.probeScreenCaptureLive()
            }
        }
    }

    public func refreshStatuses() {
        if CGPreflightScreenCaptureAccess() {
            hasScreenCapture = true
        }
        hasAccessibility = AXIsProcessTrusted()
        hasInputMonitoring = CGPreflightListenEventAccess()
        hasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        hasCamera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
        Task { @MainActor [weak self] in
            await self?.refreshNotificationsAsync()
        }
    }

    public func refreshNotificationsAsync() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        hasNotifications = (
            settings.authorizationStatus == .authorized ||
            settings.authorizationStatus == .provisional
        )
    }

    /// Performs a genuine live `ScreenCaptureKit` check without triggering a duplicate system prompt loop.
    @discardableResult
    public func probeScreenCaptureLive() async -> Bool {
        do {
            _ = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            hasScreenCapture = true
            return true
        } catch {
            hasScreenCapture = CGPreflightScreenCaptureAccess()
            return hasScreenCapture
        }
    }

    /// Used ONLY when the user explicitly clicks the "授权" button in onboarding/settings.
    public func requestScreenCaptureExplicitly() {
        if !CGPreflightScreenCaptureAccess() {
            _ = CGRequestScreenCaptureAccess()
        }
        openSystemSettingsPane("Privacy_ScreenCapture")
    }

    /// Never call with `prompt: true` inside background loops; only call when user explicitly clicks "授权".
    @discardableResult
    public func requestAccessibilityIfNeeded(prompt: Bool = false) -> Bool {
        if AXIsProcessTrusted() {
            hasAccessibility = true
            return true
        }
        if prompt {
            let key = "AXTrustedCheckOptionPrompt" as CFString
            let options = [key: true] as CFDictionary
            let trusted = AXIsProcessTrustedWithOptions(options)
            hasAccessibility = trusted
            return trusted
        }
        hasAccessibility = false
        return false
    }

    @discardableResult
    public func requestInputMonitoringIfNeeded(prompt: Bool = false) -> Bool {
        if CGPreflightListenEventAccess() {
            hasInputMonitoring = true
            return true
        }
        if prompt {
            let granted = CGRequestListenEventAccess()
            hasInputMonitoring = granted
            return granted
        }
        hasInputMonitoring = false
        return false
    }

    public func requestMicrophoneIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized {
            hasMicrophone = true
            return true
        }
        if status == .denied || status == .restricted {
            openMicrophoneSettings()
            return false
        }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        hasMicrophone = granted
        return granted
    }

    public func requestCameraIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .video)
        if status == .authorized {
            hasCamera = true
            return true
        }
        if status == .denied || status == .restricted {
            openCameraSettings()
            return false
        }
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        hasCamera = granted
        return granted
    }

    @discardableResult
    public func requestNotificationsExplicitly() async -> Bool {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
            hasNotifications = true
            return true
        }
        if settings.authorizationStatus == .denied {
            openNotificationsSettings()
            return false
        }
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            hasNotifications = granted
            if !granted {
                openNotificationsSettings()
            }
            return granted
        } catch {
            openNotificationsSettings()
            return false
        }
    }

    public func openMicrophoneSettings() {
        openSystemSettingsPane("Privacy_Microphone")
    }

    public func openCameraSettings() {
        openSystemSettingsPane("Privacy_Camera")
    }

    public func openPasteboardSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Pasteboard") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openNotificationsSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") {
            NSWorkspace.shared.open(url)
        }
    }

    public func openSystemSettingsPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }

    /// Resets stale TCC entries for `com.anymoice.Prism` (common after replacing an ad-hoc signed build)
    /// and cleanly relaunches Prism so newly granted toggles take effect immediately.
    public func resetStaleTCCAndRelaunch() {
        let bundleID = Bundle.main.bundleIdentifier ?? "com.anymoice.Prism"
        let services = ["ScreenCapture", "Accessibility", "ListenEvent"]
        for service in services {
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
            proc.arguments = ["reset", service, bundleID]
            try? proc.run()
            proc.waitUntilExit()
        }
        lastStatusNote = "已清除旧版本失效授权缓存，正在重启 Prism..."
        relaunchSelf()
    }

    /// Cleanly relaunches the running `.app` bundle (required by macOS after toggling Screen Recording ON).
    public func relaunchSelf() {
        let appURL = Bundle.main.bundleURL
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/bin/sh")
        proc.arguments = ["-c", "sleep 0.6; open -n \"\(appURL.path)\""]
        try? proc.run()
        NSApplication.shared.terminate(nil)
    }

    /// Presents a clear, non-looping guidance alert only when `SCShareableContent` genuinely fails with denial.
    public func presentScreenCaptureTroubleshooter(error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .informational
        alert.messageText = "需要“屏幕与系统音频录制”权限"
        alert.informativeText = """
        当前系统拒绝了 Prism 的屏幕捕获请求（\(error.localizedDescription)）。

        如果你已经在系统设置里打开了 Prism 开关但依然弹窗：
        1. 这是因为自用版覆盖更新后，macOS 仍缓存了旧版本的签名记录；
        2. 点击下方「重置旧授权缓存并重启」即可自动清除失效缓存并重启生效；
        3. 若刚刚首次打开开关，点击「重启 Prism」即可立即生效。
        """
        alert.addButton(withTitle: "打开系统设置")
        alert.addButton(withTitle: "重启 Prism")
        alert.addButton(withTitle: "重置旧授权缓存并重启")
        alert.addButton(withTitle: "取消")

        let response = alert.runModal()
        switch response {
        case .alertFirstButtonReturn:
            openSystemSettingsPane("Privacy_ScreenCapture")
        case .alertSecondButtonReturn:
            relaunchSelf()
        case .alertThirdButtonReturn:
            resetStaleTCCAndRelaunch()
        default:
            break
        }
    }
}
