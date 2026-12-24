import AppKit
import Carbon

/// System-wide low-latency hotkey manager backed by Carbon `RegisterEventHotKey`.
/// Works globally across all Spaces without requiring Accessibility or Input Monitoring TCC prompts.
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
            case .captureArea: return "区域截图 (⌥A)"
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
    }
}
