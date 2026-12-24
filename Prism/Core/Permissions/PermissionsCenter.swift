import AppKit
import ApplicationServices
import AVFoundation
import CoreGraphics
import Observation

/// On-demand macOS TCC permission checker & System Settings router.
/// Never spams prompts on startup; requests permissions only when the user invokes a feature.
@MainActor
@Observable
public final class PermissionsCenter {
    public static let shared = PermissionsCenter()

    public private(set) var hasScreenCapture: Bool = false
    public private(set) var hasAccessibility: Bool = false
    public private(set) var hasInputMonitoring: Bool = false
    public private(set) var hasMicrophone: Bool = false
    public private(set) var hasCamera: Bool = false

    private init() {
        refreshStatuses()
    }

    public func refreshStatuses() {
        hasScreenCapture = CGPreflightScreenCaptureAccess()
        hasAccessibility = AXIsProcessTrusted()
        hasInputMonitoring = CGPreflightListenEventAccess()
        hasMicrophone = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        hasCamera = AVCaptureDevice.authorizationStatus(for: .video) == .authorized
    }

    @discardableResult
    public func requestScreenCaptureIfNeeded() -> Bool {
        if CGPreflightScreenCaptureAccess() {
            hasScreenCapture = true
            return true
        }
        let granted = CGRequestScreenCaptureAccess()
        hasScreenCapture = granted
        return granted
    }

    @discardableResult
    public func requestAccessibilityIfNeeded(prompt: Bool = true) -> Bool {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        let options = [key: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        hasAccessibility = trusted
        return trusted
    }

    @discardableResult
    public func requestInputMonitoringIfNeeded() -> Bool {
        if CGPreflightListenEventAccess() {
            hasInputMonitoring = true
            return true
        }
        let granted = CGRequestListenEventAccess()
        hasInputMonitoring = granted
        return granted
    }

    public func requestMicrophoneIfNeeded() async -> Bool {
        let status = AVCaptureDevice.authorizationStatus(for: .audio)
        if status == .authorized {
            hasMicrophone = true
            return true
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
        let granted = await AVCaptureDevice.requestAccess(for: .video)
        hasCamera = granted
        return granted
    }

    public func openSystemSettingsPane(_ anchor: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(anchor)") {
            NSWorkspace.shared.open(url)
        }
    }
}
