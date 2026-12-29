import AppKit
import Carbon
import CoreGraphics
import Foundation
import IOKit.hid
import Observation
import QuartzCore

public struct ConnectedHIDMouse: Identifiable, Equatable, Sendable {
    public var id: String { deviceKey }
    public let deviceKey: String
    public let productName: String
    public let transport: String

    public init(deviceKey: String, productName: String, transport: String) {
        self.deviceKey = deviceKey
        self.productName = productName
        self.transport = transport
    }
}

/// Configuration snapshot read under minimal lock inside the `CGEventTap` callback
/// so wheel, middle-drag & side-button event handling stays well below 0.5 ms latency.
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
    public var middleClickDragScrollEnabled: Bool
    public var sideButtonMode: PrismSettings.MouseSideButtonMode
    public var excludedBundleIDs: Set<String>
    public var appProfiles: [String: PrismSettings.MouseScrollAppProfile]
    public var activeDeviceProfile: PrismSettings.MouseHIDDeviceProfile?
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
        middleClickDragScrollEnabled: Bool = false,
        sideButtonMode: PrismSettings.MouseSideButtonMode = .passthrough,
        excludedBundleIDs: Set<String> = [],
        appProfiles: [String: PrismSettings.MouseScrollAppProfile] = [:],
        activeDeviceProfile: PrismSettings.MouseHIDDeviceProfile? = nil,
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
        self.middleClickDragScrollEnabled = middleClickDragScrollEnabled
        self.sideButtonMode = sideButtonMode
        self.excludedBundleIDs = excludedBundleIDs
        self.appProfiles = appProfiles
        self.activeDeviceProfile = activeDeviceProfile
        self.currentFrontBundleID = currentFrontBundleID
    }
}

/// Pure, unit-testable wheel event classification, modifier transformation & per-app/per-device impulse calculation helper.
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

    /// Computes signed pixel impulse `(dy, dx)` for a mouse wheel notch given global, per-device & per-app config plus modifier keys.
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
        let devMult = config.activeDeviceProfile?.speedMultiplier ?? 1.0
        let flywheelMult = (optionHeld && config.optionFlywheelEnabled) ? 3.0 : 1.0
        let scale = config.stepSize * config.speed * devMult * appMult * flywheelMult

        let effectiveReverseY = config.activeDeviceProfile?.reverseVertical ?? config.reverseVertical
        let signY: Double = effectiveReverseY ? -1.0 : 1.0
        let signX: Double = config.reverseHorizontal ? -1.0 : 1.0

        // Shift + Vertical Wheel -> Horizontal Scroll
        if shiftHeld && config.shiftHorizontalEnabled && rawDeltaX == 0 && rawDeltaY != 0 {
            return (0, rawDeltaY * signY * scale)
        }

        return (rawDeltaY * signY * scale, rawDeltaX * signX * scale)
    }
}

private final class ScrollDisplayLinkTarget: NSObject {
    let onFrame: (CFTimeInterval) -> Void

    init(onFrame: @escaping (CFTimeInterval) -> Void) {
        self.onFrame = onFrame
    }

    @objc func step(_ link: CADisplayLink) {
        let rawDT = link.targetTimestamp - link.timestamp
        let dt = min(max(rawDT > 0 ? rawDT : (1.0 / 120.0), 1.0 / 240.0), 1.0 / 30.0)
        onFrame(dt)
    }
}

/// Thread-safe smooth-scroll state with ProMotion VSync `CADisplayLink` emitter (and headless timer fallback).
private final class MouseScrollRuntime: @unchecked Sendable {
    let lock = NSLock()
    var config = MouseScrollConfigSnapshot()
    var remainingY: Double = 0
    var remainingX: Double = 0
    var eventTap: CFMachPort?

    // Middle-button drag-to-scroll state
    var middleButtonOrigin: CGPoint?
    var middleButtonLastPoint: CGPoint?
    var middleDragActive: Bool = false

    private var displayLink: CADisplayLink?
    private var displayLinkTarget: ScrollDisplayLinkTarget?
    private var fallbackTimer: DispatchSourceTimer?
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
        lock.withLock {
            if (remainingY > 0 && dy < 0) || (remainingY < 0 && dy > 0) {
                remainingY = 0
            }
            if (remainingX > 0 && dx < 0) || (remainingX < 0 && dx > 0) {
                remainingX = 0
            }
            remainingY += dy
            remainingX += dx
        }
        ensureAnimationRunning()
    }

    func stopAnimationLoop() {
        lock.withLock {
            remainingY = 0
            remainingX = 0
            fallbackTimer?.cancel()
            fallbackTimer = nil
        }
        DispatchQueue.main.async { [weak self] in
            self?.displayLink?.isPaused = true
        }
    }

    func teardownDisplayLink() {
        stopAnimationLoop()
        DispatchQueue.main.async { [weak self] in
            self?.displayLink?.invalidate()
            self?.displayLink = nil
            self?.displayLinkTarget = nil
        }
    }

    private func ensureAnimationRunning() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let existing = self.displayLink {
                if existing.isPaused {
                    existing.isPaused = false
                }
                return
            }
            let screen = NSScreen.screens.first(where: { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) })
                ?? NSScreen.main
            if let screen {
                let target = ScrollDisplayLinkTarget { [weak self] dt in
                    self?.tickSmoothFrame(dt: dt)
                }
                let link = screen.displayLink(target: target, selector: #selector(ScrollDisplayLinkTarget.step(_:)))
                link.preferredFrameRateRange = CAFrameRateRange(minimum: 60, maximum: 144, preferred: 120)
                link.add(to: .main, forMode: .common)
                self.displayLinkTarget = target
                self.displayLink = link
                link.isPaused = false
            } else {
                self.startFallbackTimerIfNeeded()
            }
        }
    }

    private func startFallbackTimerIfNeeded() {
        let alreadyRunning = lock.withLock { fallbackTimer != nil }
        guard !alreadyRunning else { return }
        let timer = DispatchSource.makeTimerSource(queue: timerQueue)
        timer.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(400))
        timer.setEventHandler { [weak self] in
            self?.tickSmoothFrame(dt: 0.008333)
        }
        lock.withLock {
            fallbackTimer?.cancel()
            fallbackTimer = timer
        }
        timer.resume()
    }

    private func tickSmoothFrame(dt: CFTimeInterval) {
        var emitY: Double = 0
        var emitX: Double = 0
        var shouldStop = false

        lock.withLock {
            let inertia = max(config.inertiaDuration, 0.06)
            let factor = min(max(dt / (inertia * 0.28), 0.05), 0.65)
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

    func postSyntheticPixelScroll(dy: Int32, dx: Int32) {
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

/// Module 8: 100% Independent Native macOS Mouse Scroll, HID Per-Device Profile & Side-Button Enhancer (`CGEventTap` + `CADisplayLink` + `IOHIDManager`).
@MainActor
@Observable
public final class MouseScrollEngine {
    public static let shared = MouseScrollEngine()

    public private(set) var isTapActive: Bool = false
    public private(set) var lastStatusMessage: String = "未启动"
    public private(set) var connectedHIDMice: [ConnectedHIDMouse] = []
    public var isTemporarilyPaused: Bool = false {
        didSet { pushConfigSnapshot() }
    }

    private let runtime = MouseScrollRuntime()
    private var runLoopSource: CFRunLoopSource?
    private var appSwitchObserver: NSObjectProtocol?

    private init() {
        refreshConnectedHIDMice()
        observeFrontmostApp()
    }

    /// Enumerates connected USB / Bluetooth HID mice via `IOHIDManager` (without requiring Input Monitoring permission).
    public nonisolated static func enumerateConnectedHIDMice() -> [ConnectedHIDMouse] {
        let mgr = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        let matchDict: [String: Any] = [
            kIOHIDDeviceUsagePageKey as String: kHIDPage_GenericDesktop,
            kIOHIDDeviceUsageKey as String: kHIDUsage_GD_Mouse
        ]
        IOHIDManagerSetDeviceMatching(mgr, matchDict as CFDictionary)
        _ = IOHIDManagerOpen(mgr, IOOptionBits(kIOHIDOptionsTypeNone))
        defer { _ = IOHIDManagerClose(mgr, IOOptionBits(kIOHIDOptionsTypeNone)) }

        guard let rawSet = IOHIDManagerCopyDevices(mgr) as? Set<IOHIDDevice> else {
            return []
        }

        var seenKeys = Set<String>()
        var mice: [ConnectedHIDMouse] = []

        for dev in rawSet {
            let vid = (IOHIDDeviceGetProperty(dev, kIOHIDVendorIDKey as CFString) as? NSNumber)?.intValue ?? 0
            let pid = (IOHIDDeviceGetProperty(dev, kIOHIDProductIDKey as CFString) as? NSNumber)?.intValue ?? 0
            let name = (IOHIDDeviceGetProperty(dev, kIOHIDProductKey as CFString) as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? "External HID Mouse"
            let transport = (IOHIDDeviceGetProperty(dev, kIOHIDTransportKey as CFString) as? String) ?? "USB/BLE"

            if name.localizedCaseInsensitiveContains("Trackpad") {
                continue
            }
            let key = String(format: "%04X:%04X", vid, pid)
            guard !seenKeys.contains(key) else { continue }
            seenKeys.insert(key)
            mice.append(ConnectedHIDMouse(deviceKey: key, productName: name, transport: transport))
        }

        return mice.sorted { $0.productName.localizedStandardCompare($1.productName) == .orderedAscending }
    }

    public func refreshConnectedHIDMice() {
        connectedHIDMice = Self.enumerateConnectedHIDMice()
        pushConfigSnapshot()
    }

    public func syncRunningState() {
        refreshConnectedHIDMice()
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

        let connectedKeys = Set(connectedHIDMice.map(\.deviceKey))
        let matchedDeviceProfile = s.mouseDeviceProfiles.first(where: { connectedKeys.contains($0.deviceKey) })
            ?? s.mouseDeviceProfiles.first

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
                middleClickDragScrollEnabled: s.mouseMiddleClickDragScrollEnabled,
                sideButtonMode: s.mouseScrollSideButtonMode,
                excludedBundleIDs: Set(s.mouseScrollExcludedBundleIDs),
                appProfiles: profileDict,
                activeDeviceProfile: matchedDeviceProfile,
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
            (1 << CGEventType.otherMouseDown.rawValue) |
            (1 << CGEventType.otherMouseDragged.rawValue) |
            (1 << CGEventType.otherMouseUp.rawValue)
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

            let isFrontExcluded = !cfg.currentFrontBundleID.isEmpty &&
                (cfg.excludedBundleIDs.contains(cfg.currentFrontBundleID) ||
                 cfg.appProfiles[cfg.currentFrontBundleID]?.isExcluded == true)

            // Middle-Click (Button 2) Drag-to-Scroll & External Mouse Side Buttons (Button 3 / 4)
            if type == .otherMouseDown || type == .otherMouseDragged || type == .otherMouseUp {
                guard !isFrontExcluded else {
                    return Unmanaged.passUnretained(event)
                }
                let btn = event.getIntegerValueField(.mouseEventButtonNumber)

                if btn == 2 && cfg.middleClickDragScrollEnabled {
                    let loc = event.location
                    if type == .otherMouseDown {
                        rt.lock.withLock {
                            rt.middleButtonOrigin = loc
                            rt.middleButtonLastPoint = loc
                            rt.middleDragActive = false
                        }
                        return Unmanaged.passUnretained(event)
                    } else if type == .otherMouseDragged {
                        var delta: CGPoint?
                        rt.lock.withLock {
                            guard let origin = rt.middleButtonOrigin,
                                  let last = rt.middleButtonLastPoint else { return }
                            if !rt.middleDragActive {
                                let dist = hypot(loc.x - origin.x, loc.y - origin.y)
                                if dist >= 4.0 {
                                    rt.middleDragActive = true
                                }
                            }
                            if rt.middleDragActive {
                                delta = CGPoint(x: loc.x - last.x, y: loc.y - last.y)
                                rt.middleButtonLastPoint = loc
                            }
                        }
                        if let delta {
                            let pxY = Int32((-delta.y * 2.1).rounded())
                            let pxX = Int32((-delta.x * 2.1).rounded())
                            if pxY != 0 || pxX != 0 {
                                rt.postSyntheticPixelScroll(dy: pxY, dx: pxX)
                            }
                            return nil
                        }
                        return Unmanaged.passUnretained(event)
                    } else if type == .otherMouseUp {
                        let swallowUp = rt.lock.withLock { () -> Bool in
                            let wasDragging = rt.middleDragActive
                            rt.middleButtonOrigin = nil
                            rt.middleButtonLastPoint = nil
                            rt.middleDragActive = false
                            return wasDragging
                        }
                        return swallowUp ? nil : Unmanaged.passUnretained(event)
                    }
                }

                if type == .otherMouseDown, (btn == 3 || btn == 4), cfg.sideButtonMode != .passthrough {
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

                return Unmanaged.passUnretained(event)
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
                let effectiveReverseY = cfg.activeDeviceProfile?.reverseVertical ?? cfg.reverseVertical
                let signY: Int64 = effectiveReverseY ? -1 : 1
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
        self.lastStatusMessage = "运行中（ProMotion VSync 平滑引擎 · 仅接管外接鼠标，完全放行触控板）"
    }

    public func stop() {
        runtime.teardownDisplayLink()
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
