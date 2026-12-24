import AppKit
import Carbon

/// System-wide low-latency hotkey manager backed by Carbon `RegisterEventHotKey`
/// PLUS 1Capture-style Double-Tap Modifier Key trigger (e.g., double-tap Option ⌥ to open unified capture).
@MainActor
public final class GlobalHotKeyCenter {
    public static let shared = GlobalHotKeyCenter()

    public enum Action: UInt32, CaseIterable, Sendable {
        case captureArea = 1
        case captureWindow = 2
        case captureOCR = 3
        case toggleRecorder = 4
        case toggleClipboard = 5
        case triggerBreak = 6

        public var label: String {
            switch self {
            case .captureArea: return "全能截图 / 录屏 / 长截图统一入口 (⌥A / 双击⌥)"
            case .captureWindow: return "窗口截图 (⌥W)"
            case .captureOCR: return "截图识字 OCR (⌥O)"
            case .toggleRecorder: return "开始/停止录屏 (⌥R)"
            case .toggleClipboard: return "剪贴板历史面板 (⌥V)"
            case .triggerBreak: return "立即进入护眼休息 (⌥B)"
            }
        }

        fileprivate var defaultBinding: (keyCode: UInt32, modifiers: UInt32) {
            switch self {
            case .captureArea:     return (UInt32(kVK_ANSI_A), UInt32(optionKey))
            case .captureWindow:   return (UInt32(kVK_ANSI_W), UInt32(optionKey))
            case .captureOCR:      return (UInt32(kVK_ANSI_O), UInt32(optionKey))
            case .toggleRecorder:  return (UInt32(kVK_ANSI_R), UInt32(optionKey))
            case .toggleClipboard: return (UInt32(kVK_ANSI_V), UInt32(optionKey))
            case .triggerBreak:    return (UInt32(kVK_ANSI_B), UInt32(optionKey))
            }
        }
    }

    public var onTrigger: ((Action) -> Void)?

    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [Action: EventHotKeyRef] = [:]
    private let signature: OSType = 0x5052534D // 'PRSM'

    // Double-tap modifier detection state
    private var flagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var keyDownMonitor: Any?
    private var lastModifierPressTime: TimeInterval = 0
    private var modifierWasDownAlone: Bool = false

    private init() {}

    public func installDefaultShortcuts() {
        uninstallAll()

        var eventSpec = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )

        let callback: EventHandlerUPP = { _, event, _ in
            guard let event else { return noErr }
            var hotKeyID = EventHotKeyID()
            let status = GetEventParameter(
                event,
                EventParamName(kEventParamDirectObject),
                EventParamType(typeEventHotKeyID),
                nil,
                MemoryLayout<EventHotKeyID>.size,
                nil,
                &hotKeyID
            )
            if status == noErr, let action = Action(rawValue: hotKeyID.id) {
                Task { @MainActor in
                    GlobalHotKeyCenter.shared.onTrigger?(action)
                }
            }
            return noErr
        }

        InstallEventHandler(
            GetApplicationEventTarget(),
            callback,
            1,
            &eventSpec,
            nil,
            &eventHandlerRef
        )

        let settings = PrismSettings.shared
        for action in Action.allCases {
            guard isActionEnabled(action, settings: settings) else { continue }
            let binding = action.defaultBinding
            let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
            var ref: EventHotKeyRef?
            let err = RegisterEventHotKey(
                binding.keyCode,
                binding.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if err == noErr, let ref {
                registeredRefs[action] = ref
            }
        }

        if settings.isCaptureEnabled && settings.doubleTapModifier != .disabled {
            installDoubleTapModifierMonitor()
        }
    }

    private func installDoubleTapModifierMonitor() {
        flagsMonitor = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            Task { @MainActor in
                self?.handleFlagsChanged(event)
            }
        }
        localFlagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { [weak self] event in
            self?.handleFlagsChanged(event)
            return event
        }
        keyDownMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { [weak self] _ in
            Task { @MainActor in
                // Cancel double-tap if another regular key was pressed between modifier taps
                self?.modifierWasDownAlone = false
                self?.lastModifierPressTime = 0
            }
        }
    }

    private func handleFlagsChanged(_ event: NSEvent) {
        let mode = PrismSettings.shared.doubleTapModifier
        guard mode != .disabled else { return }

        let targetFlag: NSEvent.ModifierFlags
        switch mode {
        case .option: targetFlag = .option
        case .command: targetFlag = .command
        case .control: targetFlag = .control
        case .disabled: return
        }

        let cleanFlags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if cleanFlags == targetFlag {
            modifierWasDownAlone = true
        } else if cleanFlags.isEmpty && modifierWasDownAlone {
            modifierWasDownAlone = false
            let now = ProcessInfo.processInfo.systemUptime
            if now - lastModifierPressTime < 0.34 {
                lastModifierPressTime = 0
                onTrigger?(.captureArea)
            } else {
                lastModifierPressTime = now
            }
        } else {
            modifierWasDownAlone = false
        }
    }

    private func isActionEnabled(_ action: Action, settings: PrismSettings) -> Bool {
        switch action {
        case .captureArea, .captureWindow, .captureOCR:
            return settings.isCaptureEnabled
        case .toggleRecorder:
            return settings.isRecorderEnabled
        case .toggleClipboard:
            return settings.isClipboardEnabled
        case .triggerBreak:
            return settings.isWellnessEnabled
        }
    }

    public func uninstallAll() {
        for (_, ref) in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
        if let eventHandlerRef {
            RemoveEventHandler(eventHandlerRef)
            self.eventHandlerRef = nil
        }
        if let flagsMonitor {
            NSEvent.removeMonitor(flagsMonitor)
            self.flagsMonitor = nil
        }
        if let localFlagsMonitor {
            NSEvent.removeMonitor(localFlagsMonitor)
            self.localFlagsMonitor = nil
        }
        if let keyDownMonitor {
            NSEvent.removeMonitor(keyDownMonitor)
            self.keyDownMonitor = nil
        }
    }
}
