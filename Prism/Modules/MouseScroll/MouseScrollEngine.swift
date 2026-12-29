import AppKit
import Carbon
import CoreGraphics
import Foundation
import Observation

/// Configuration snapshot read under minimal lock inside the `CGEventTap` callback
/// so wheel & side-button event handling stays well below 0.5 ms latency.
public struct MouseScrollConfigSnapshot: Sendable {
    public var isEnabled: Bool
    public var isPaused: Bool
    public var reverseVertical: Bool
    public var reverseHorizontal: Bool
    public var smoothEnabled: Bool
    public var stepSize: Double
    public var speed: Double
    public var inertiaDuration: Double
    public var shiftHorizontalEnabled: Bool
    public var optionFlywheelEnabled: Bool
    public var sideButtonMode: PrismSettings.MouseSideButtonMode
    public var excludedBundleIDs: Set<String>
    public var appProfiles: [String: PrismSettings.MouseScrollAppProfile]
    public var currentFrontBundleID: String

    public init(
        isEnabled: Bool = false,
        isPaused: Bool = false,
        reverseVertical: Bool = true,
        reverseHorizontal: Bool = false,
        smoothEnabled: Bool = true,
        stepSize: Double = 36.0,
        speed: Double = 1.0,
        inertiaDuration: Double = 0.28,
        shiftHorizontalEnabled: Bool = true,
        optionFlywheelEnabled: Bool = true,
        sideButtonMode: PrismSettings.MouseSideButtonMode = .passthrough,
        excludedBundleIDs: Set<String> = [],
        appProfiles: [String: PrismSettings.MouseScrollAppProfile] = [:],
        currentFrontBundleID: String = ""
    ) {
        self.isEnabled = isEnabled
        self.isPaused = isPaused
        self.reverseVertical = reverseVertical
        self.reverseHorizontal = reverseHorizontal
        self.smoothEnabled = smoothEnabled
        self.stepSize = stepSize
        self.speed = speed
        self.inertiaDuration = inertiaDuration
        self.shiftHorizontalEnabled = shiftHorizontalEnabled
        self.optionFlywheelEnabled = optionFlywheelEnabled
        self.sideButtonMode = sideButtonMode
        self.excludedBundleIDs = excludedBundleIDs
        self.appProfiles = appProfiles
        self.currentFrontBundleID = currentFrontBundleID
    }
}

/// Pure, unit-testable wheel event classification, modifier transformation & per-app impulse calculation helper.
public enum MouseScrollMath {
    /// Unique `eventSourceUserData` tag marking synthetic smooth-scroll events emitted by Prism.
    public static let syntheticEventTag: Int64 = 0x5052_534D // 'PRSM'

    /// Returns `true` only for discrete mouse wheel ticks (non-continuous), never for Trackpad / Magic Mouse.
    public static func isDiscreteMouseWheel(isContinuous: Int64, userData: Int64) -> Bool {
        if userData == syntheticEventTag { return false }
        return isContinuous == 0
    }

    public static func effectiveSmoothEnabled(for config: MouseScrollConfigSnapshot) -> Bool {
        if !config.currentFrontBundleID.isEmpty,
           let override = config.appProfiles[config.currentFrontBundleID]?.smoothOverride {
            return override
        }
        return config.smoothEnabled
    }

    /// Computes signed pixel impulse `(dy, dx)` for a mouse wheel notch given global & per-app config plus modifier keys.
    public static func computeImpulse(
        rawDeltaY: Double,
        rawDeltaX: Double,
        shiftHeld: Bool = false,
        optionHeld: Bool = false,
        config: MouseScrollConfigSnapshot
    ) -> (dy: Double, dx: Double)? {
        guard config.isEnabled, !config.isPaused else { return nil }
        if !config.currentFrontBundleID.isEmpty {
            if config.excludedBundleIDs.contains(config.currentFrontBundleID) {
                return nil
            }
            if config.appProfiles[config.currentFrontBundleID]?.isExcluded == true {
                return nil
            }
        }

        let appMult = config.appProfiles[config.currentFrontBundleID]?.speedMultiplier ?? 1.0
        let flywheelMult = (optionHeld && config.optionFlywheelEnabled) ? 3.0 : 1.0
        let scale = config.stepSize * config.speed * appMult * flywheelMult

        let signY: Double = config.reverseVertical ? -1.0 : 1.0
        let signX: Double = config.reverseHorizontal ? -1.0 : 1.0

        // Shift + Vertical Wheel -> Horizontal Scroll
        if shiftHeld && config.shiftHorizontalEnabled && rawDeltaX == 0 && rawDeltaY != 0 {
            return (0, rawDeltaY * signY * scale)
        }

        return (rawDeltaY * signY * scale, rawDeltaX * signX * scale)
    }
}

/// Thread-safe smooth-scroll state & 120Hz exponential-decay emitter.
private final class MouseScrollRuntime: @unchecked Sendable {
    let lock = NSLock()
    var config = MouseScrollConfigSnapshot()
    var remainingY: Double = 0
    var remainingX: Double = 0
    var eventTap: CFMachPort?
    private var animationTimer: DispatchSourceTimer?
    private let timerQueue = DispatchQueue(label: "com.anymoice.prism.mousescroll.smooth", qos: .userInteractive)

    func updateConfig(_ newConfig: MouseScrollConfigSnapshot) {
        lock.withLock {
            config = newConfig
        }
    }

    func updateFrontBundleID(_ bundleID: String) {
        lock.withLock {
            config.currentFrontBundleID = bundleID
        }
    }

    func enqueueSmoothDelta(dy: Double, dx: Double) {
        var shouldStartTimer = false
        lock.withLock {
            if (remainingY > 0 && dy < 0) || (remainingY < 0 && dy > 0) {
                remainingY = 0
            }
            if (remainingX > 0 && dx < 0) || (remainingX < 0 && dx > 0) {
                remainingX = 0
            }
            remainingY += dy
            remainingX += dx
            if animationTimer == nil {
                shouldStartTimer = true
            }
        }
        if shouldStartTimer {
            startAnimationLoop()
        }
    }

    func stopAnimationLoop() {
        lock.withLock {
            remainingY = 0
            remainingX = 0
            animationTimer?.cancel()
            animationTimer = nil
        }
    }

    private func startAnimationLoop() {
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        // 120Hz (8.33ms) smooth tick
        timer.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(500))
        timer.setEventHandler { [weak self] in
            self?.tickSmoothFrame()
        }
        lock.withLock {
            animationTimer?.cancel()
            animationTimer = timer
        }
        timer.resume()
    }

    private func tickSmoothFrame() {
        var emitY: Double = 0
        var emitX: Double = 0
        var shouldStop = false

        lock.withLock {
            let inertia = max(config.inertiaDuration, 0.06)
            let factor = min(max(0.008333 / (inertia * 0.28), 0.08), 0.65)
            emitY = remainingY * factor
            emitX = remainingX * factor
            remainingY -= emitY
            remainingX -= emitX

            if abs(remainingY) < 0.35 && abs(remainingX) < 0.35 {
                emitY += remainingY
                emitX += remainingX
                remainingY = 0
                remainingX = 0
                shouldStop = true
            }
        }

        let pxY = Int32(emitY.rounded())
        let pxX = Int32(emitX.rounded())
        if pxY != 0 || pxX != 0 {
            postSyntheticPixelScroll(dy: pxY, dx: pxX)
        }

        if shouldStop {
            stopAnimationLoop()
        }
    }

    private func postSyntheticPixelScroll(dy: Int32, dx: Int32) {
        guard let ev = CGEvent(
            scrollWheelEvent2Source: nil,
            units: .pixel,
            wheelCount: 2,
            wheel1: dy,
            wheel2: dx,
            wheel3: 0
        ) else { return }
        ev.setIntegerValueField(.eventSourceUserData, value: MouseScrollMath.syntheticEventTag)
        ev.post(tap: .cghidEventTap)
    }

    func postCommandBracketNavigation(isBack: Bool) {
        let src = CGEventSource(stateID: .combinedSessionState)
        let key = CGKeyCode(isBack ? kVK_ANSI_LeftBracket : kVK_ANSI_RightBracket)
        let down = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: true)
        down?.flags = .maskCommand
        let up = CGEvent(keyboardEventSource: src, virtualKey: key, keyDown: false)
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }
}

/// Module 8: 100% Independent Native macOS Mouse Scroll & Side-Button Enhancer (`CGEventTap`).
/// - Reverses ONLY discrete mouse wheel direction (leaves Trackpad / Magic Mouse completely untouched).
/// - Independent Vertical & Horizontal axis reversal + smooth 120Hz pixel scrolling.
/// - `Shift + Wheel` horizontal scroll, `Option + Wheel` 3x flywheel boost, and Side Button 4/5 mapping.
/// - Per-app speed multiplier, smooth override, or exclusion + automatic recovery on `tapDisabledByTimeout`.
@MainActor
@Observable
public final class MouseScrollEngine {
    public static let shared = MouseScrollEngine()

    public private(set) var isTapActive: Bool = false
    public private(set) var lastStatusMessage: String = "未启动"
    public var isTemporarilyPaused: Bool = false {
        didSet { pushConfigSnapshot() }
    }

    private let runtime = MouseScrollRuntime()
    private var runLoopSource: CFRunLoopSource?
    private var appSwitchObserver: NSObjectProtocol?

    private init() {
        observeFrontmostApp()
    }

    public func syncRunningState() {
        pushConfigSnapshot()
        if PrismSettings.shared.isMouseScrollEnabled {
            startIfPermitted()
        } else {
            stop()
        }
    }

    public func pushConfigSnapshot() {
        let s = PrismSettings.shared
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier ?? ""
        var profileDict: [String: PrismSettings.MouseScrollAppProfile] = [:]
        for p in s.mouseScrollAppProfiles {
            profileDict[p.bundleID] = p
        }

        runtime.updateConfig(
            MouseScrollConfigSnapshot(
                isEnabled: s.isMouseScrollEnabled,
                isPaused: isTemporarilyPaused,
                reverseVertical: s.mouseScrollReverseVertical,
                reverseHorizontal: s.mouseScrollReverseHorizontal,
                smoothEnabled: s.mouseScrollSmoothEnabled,
                stepSize: s.mouseScrollStepSize,
                speed: s.mouseScrollSpeed,
                inertiaDuration: s.mouseScrollInertiaDuration,
                shiftHorizontalEnabled: s.mouseScrollShiftHorizontalEnabled,
                optionFlywheelEnabled: s.mouseScrollOptionFlywheelEnabled,
                sideButtonMode: s.mouseScrollSideButtonMode,
                excludedBundleIDs: Set(s.mouseScrollExcludedBundleIDs),
                appProfiles: profileDict,
                currentFrontBundleID: front
            )
        )
    }

    public func startIfPermitted() {
        guard !isTapActive else {
            pushConfigSnapshot()
            return
        }
        guard PermissionsCenter.shared.hasAccessibility else {
            lastStatusMessage = "需要辅助功能权限才能接管鼠标滚轮与侧键"
            return
        }

        pushConfigSnapshot()

        let mask: CGEventMask =
            (1 << CGEventType.scrollWheel.rawValue) |
            (1 << CGEventType.otherMouseDown.rawValue)
        let refcon = Unmanaged.passUnretained(runtime).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let rt = Unmanaged<MouseScrollRuntime>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = rt.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            let cfg = rt.lock.withLock { rt.config }
            guard cfg.isEnabled, !cfg.isPaused else {
                return Unmanaged.passUnretained(event)
            }

            // External Mouse Side Buttons (Button 3 = Back / Side 4, Button 4 = Forward / Side 5)
            if type == .otherMouseDown {
                guard cfg.sideButtonMode != .passthrough else {
                    return Unmanaged.passUnretained(event)
                }
                if !cfg.currentFrontBundleID.isEmpty &&
                   (cfg.excludedBundleIDs.contains(cfg.currentFrontBundleID) ||
                    cfg.appProfiles[cfg.currentFrontBundleID]?.isExcluded == true) {
                    return Unmanaged.passUnretained(event)
                }
                let btn = event.getIntegerValueField(.mouseEventButtonNumber)
                guard btn == 3 || btn == 4 else {
                    return Unmanaged.passUnretained(event)
                }
                switch cfg.sideButtonMode {
                case .passthrough:
                    return Unmanaged.passUnretained(event)
                case .browserBackForward:
                    rt.postCommandBracketNavigation(isBack: btn == 3)
                    return nil
                case .prismCaptureAndClipboard:
                    let triggerCapture = (btn == 3)
                    Task { @MainActor in
                        if triggerCapture {
                            ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
                        } else {
                            ClipboardService.shared.toggleQuickPanel()
                        }
                    }
                    return nil
                }
            }

            guard type == .scrollWheel else {
                return Unmanaged.passUnretained(event)
            }

            let isContinuous = event.getIntegerValueField(.scrollWheelEventIsContinuous)
            let userData = event.getIntegerValueField(.eventSourceUserData)
            guard MouseScrollMath.isDiscreteMouseWheel(isContinuous: isContinuous, userData: userData) else {
                return Unmanaged.passUnretained(event)
            }

            let rawY = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1)
            let rawX = event.getDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2)
            let flags = event.flags
            let shiftHeld = flags.contains(.maskShift)
            let optionHeld = flags.contains(.maskAlternate)

            guard let impulse = MouseScrollMath.computeImpulse(
                rawDeltaY: rawY,
                rawDeltaX: rawX,
                shiftHeld: shiftHeld,
                optionHeld: optionHeld,
                config: cfg
            ) else {
                return Unmanaged.passUnretained(event)
            }

            if MouseScrollMath.effectiveSmoothEnabled(for: cfg) {
                rt.enqueueSmoothDelta(dy: impulse.dy, dx: impulse.dx)
                return nil
            } else {
                let signY: Int64 = cfg.reverseVertical ? -1 : 1
                let signX: Int64 = cfg.reverseHorizontal ? -1 : 1
                let mult: Int64 = (optionHeld && cfg.optionFlywheelEnabled) ? 3 : 1
                let y = event.getIntegerValueField(.scrollWheelEventDeltaAxis1)
                let x = event.getIntegerValueField(.scrollWheelEventDeltaAxis2)

                if shiftHeld && cfg.shiftHorizontalEnabled && x == 0 && y != 0 {
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: 0)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: 0)
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: y * signY * mult)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: rawY * Double(signY * mult))
                } else {
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis1, value: y * signY * mult)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis1, value: rawY * Double(signY * mult))
                    event.setIntegerValueField(.scrollWheelEventDeltaAxis2, value: x * signX * mult)
                    event.setDoubleValueField(.scrollWheelEventFixedPtDeltaAxis2, value: rawX * Double(signX * mult))
                }
                return Unmanaged.passUnretained(event)
            }
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: callback,
            userInfo: refcon
        ) else {
            lastStatusMessage = "创建滚轮监听失败（请确认已授予辅助功能权限）"
            isTapActive = false
            return
        }

        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)

        runtime.eventTap = tap
        self.runLoopSource = source
        self.isTapActive = true
        self.lastStatusMessage = "运行中（仅接管外接鼠标滚轮与侧键，完全放行触控板）"
    }

    public func stop() {
        runtime.stopAnimationLoop()
        if let tap = runtime.eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
            runtime.eventTap = nil
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
            runLoopSource = nil
        }
        isTapActive = false
        lastStatusMessage = "已停用（零后台监听与资源占用）"
    }

    private func observeFrontmostApp() {
        appSwitchObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification,
            object: nil,
            queue: .main
        ) { [weak self] notif in
            let bundleID = (notif.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier ?? ""
            Task { @MainActor in
                self?.runtime.updateFrontBundleID(bundleID)
            }
        }
    }
}
