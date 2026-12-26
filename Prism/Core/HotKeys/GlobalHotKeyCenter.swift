import AppKit
import Carbon
import Observation
import SwiftUI

/// Serializable global hotkey binding (Carbon virtual keyCode + modifier bitmask).
public struct HotKeyBinding: Codable, Equatable, Hashable, Sendable {
    public let keyCode: UInt32
    public let modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    public var displayString: String {
        var parts = ""
        if (modifiers & UInt32(controlKey)) != 0 { parts += "⌃" }
        if (modifiers & UInt32(optionKey)) != 0 { parts += "⌥" }
        if (modifiers & UInt32(shiftKey)) != 0 { parts += "⇧" }
        if (modifiers & UInt32(cmdKey)) != 0 { parts += "⌘" }
        parts += Self.keyCodeToString(keyCode)
        return parts
    }

    public static func from(event: NSEvent) -> HotKeyBinding? {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var carbonMods: UInt32 = 0
        if flags.contains(.command) { carbonMods |= UInt32(cmdKey) }
        if flags.contains(.option) { carbonMods |= UInt32(optionKey) }
        if flags.contains(.shift) { carbonMods |= UInt32(shiftKey) }
        if flags.contains(.control) { carbonMods |= UInt32(controlKey) }
        guard carbonMods != 0 else { return nil }
        return HotKeyBinding(keyCode: UInt32(event.keyCode), modifiers: carbonMods)
    }

    public static func keyCodeToString(_ code: UInt32) -> String {
        switch Int(code) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Escape: return "Esc"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        default: return "Key\(code)"
        }
    }
}

/// System-wide low-latency hotkey manager backed by Carbon `RegisterEventHotKey`
/// PLUS custom user shortcut persistence, conflict detection, and 1Capture-style Double-Tap Modifier trigger.
@MainActor
@Observable
public final class GlobalHotKeyCenter {
    public static let shared = GlobalHotKeyCenter()

    public enum Action: UInt32, CaseIterable, Identifiable, Sendable {
        case captureArea = 1
        case captureWindow = 2
        case captureOCR = 3
        case toggleRecorder = 4
        case toggleClipboard = 5
        case triggerBreak = 6
        case commandPalette = 7
        case pasteNextInStack = 8

        public var id: UInt32 { rawValue }

        public var storageKey: String {
            switch self {
            case .captureArea: return "captureArea"
            case .captureWindow: return "captureWindow"
            case .captureOCR: return "captureOCR"
            case .toggleRecorder: return "toggleRecorder"
            case .toggleClipboard: return "toggleClipboard"
            case .triggerBreak: return "triggerBreak"
            case .commandPalette: return "commandPalette"
            case .pasteNextInStack: return "pasteNextInStack"
            }
        }

        public var title: String {
            switch self {
            case .captureArea: return "全能截图 / 贴图 / 长截图 / 区域录屏"
            case .captureWindow: return "窗口吸附截图"
            case .captureOCR: return "框选离线 OCR 识字"
            case .toggleRecorder: return "开始 / 停止高清录屏"
            case .toggleClipboard: return "唤起剪贴板历史中心"
            case .pasteNextInStack: return "粘贴剪贴板队列下一条"
            case .triggerBreak: return "立即进入护眼休息"
            case .commandPalette: return "全局 Liquid Glass 命令面板"
            }
        }

        public var defaultBinding: HotKeyBinding {
            switch self {
            case .captureArea:      return HotKeyBinding(keyCode: UInt32(kVK_ANSI_A), modifiers: UInt32(optionKey))
            case .captureWindow:    return HotKeyBinding(keyCode: UInt32(kVK_ANSI_W), modifiers: UInt32(optionKey))
            case .captureOCR:       return HotKeyBinding(keyCode: UInt32(kVK_ANSI_O), modifiers: UInt32(optionKey))
            case .toggleRecorder:   return HotKeyBinding(keyCode: UInt32(kVK_ANSI_R), modifiers: UInt32(optionKey))
            case .toggleClipboard:  return HotKeyBinding(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey))
            case .pasteNextInStack: return HotKeyBinding(keyCode: UInt32(kVK_ANSI_V), modifiers: UInt32(optionKey | shiftKey))
            case .triggerBreak:     return HotKeyBinding(keyCode: UInt32(kVK_ANSI_B), modifiers: UInt32(optionKey))
            case .commandPalette:   return HotKeyBinding(keyCode: UInt32(kVK_ANSI_P), modifiers: UInt32(cmdKey | shiftKey))
            }
        }
    }

    public var onTrigger: ((Action) -> Void)?
    public private(set) var bindings: [Action: HotKeyBinding] = [:]
    public private(set) var conflictActions: Set<Action> = []

    private var eventHandlerRef: EventHandlerRef?
    private var registeredRefs: [Action: EventHotKeyRef] = [:]
    private let signature: OSType = 0x5052534D // 'PRSM'
    private let storageDefaultsKey = "prism.hotkeys.customBindings.v1"

    // Double-tap modifier detection state
    private var flagsMonitor: Any?
    private var localFlagsMonitor: Any?
    private var keyDownMonitor: Any?
    private var lastModifierPressTime: TimeInterval = 0
    private var modifierWasDownAlone: Bool = false

    private init() {
        loadSavedBindings()
    }

    public func binding(for action: Action) -> HotKeyBinding {
        bindings[action] ?? action.defaultBinding
    }

    public func setBinding(_ newBinding: HotKeyBinding, for action: Action) {
        bindings[action] = newBinding
        persistBindings()
        installDefaultShortcuts()
    }

    public func resetBinding(for action: Action) {
        bindings[action] = action.defaultBinding
        persistBindings()
        installDefaultShortcuts()
    }

    public func resetAllBindings() {
        for action in Action.allCases {
            bindings[action] = action.defaultBinding
        }
        persistBindings()
        installDefaultShortcuts()
    }

    /// Pure helper for detecting internal duplicate bindings across actions (unit-testable).
    public static func detectDuplicateBindings(in map: [Action: HotKeyBinding]) -> Set<Action> {
        var byBinding: [HotKeyBinding: [Action]] = [:]
        for (action, binding) in map {
            byBinding[binding, default: []].append(action)
        }
        var conflicts = Set<Action>()
        for (_, actions) in byBinding where actions.count > 1 {
            for a in actions { conflicts.insert(a) }
        }
        return conflicts
    }

    private func loadSavedBindings() {
        var map: [Action: HotKeyBinding] = [:]
        for action in Action.allCases {
            map[action] = action.defaultBinding
        }
        if let data = UserDefaults.standard.data(forKey: storageDefaultsKey),
           let decoded = try? JSONDecoder().decode([String: HotKeyBinding].self, from: data) {
            for action in Action.allCases {
                if let saved = decoded[action.storageKey] {
                    map[action] = saved
                }
            }
        }
        self.bindings = map
    }

    private func persistBindings() {
        var raw: [String: HotKeyBinding] = [:]
        for (action, b) in bindings {
            raw[action.storageKey] = b
        }
        if let data = try? JSONEncoder().encode(raw) {
            UserDefaults.standard.set(data, forKey: storageDefaultsKey)
        }
    }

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
        var activeMap: [Action: HotKeyBinding] = [:]
        for action in Action.allCases where isActionEnabled(action, settings: settings) {
            activeMap[action] = binding(for: action)
        }

        var conflicts = Self.detectDuplicateBindings(in: activeMap)

        for (action, b) in activeMap {
            let hotKeyID = EventHotKeyID(signature: signature, id: action.rawValue)
            var ref: EventHotKeyRef?
            let err = RegisterEventHotKey(
                b.keyCode,
                b.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if err == noErr, let ref {
                registeredRefs[action] = ref
            } else {
                conflicts.insert(action)
            }
        }
        self.conflictActions = conflicts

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
        case .toggleClipboard, .pasteNextInStack:
            return settings.isClipboardEnabled
        case .triggerBreak:
            return settings.isWellnessEnabled
        case .commandPalette:
            return true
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

// MARK: - Visual Shortcut Recorder Control (SwiftUI Native)

public struct ShortcutRecorderButton: View {
    let action: GlobalHotKeyCenter.Action
    private let center = GlobalHotKeyCenter.shared

    @State private var isRecording: Bool = false
    @State private var localMonitor: Any?

    public init(action: GlobalHotKeyCenter.Action) {
        self.action = action
    }

    public var body: some View {
        let current = center.binding(for: action)
        let hasConflict = center.conflictActions.contains(action)

        HStack(spacing: 6) {
            if hasConflict {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                    .font(.caption)
                    .help("快捷键冲突或已被系统/其他应用占用，请点击重新录制")
            }

            Button {
                if isRecording {
                    stopRecording()
                } else {
                    startRecording()
                }
            } label: {
                Text(isRecording ? "请按下组合键..." : current.displayString)
                    .font(.system(size: 12, weight: .semibold, design: .monospaced))
                    .frame(minWidth: 92)
            }
            .buttonStyle(.glass)
            .tint(isRecording ? .blue : (hasConflict ? .orange : nil))
            .controlSize(.small)

            if current != action.defaultBinding {
                Button {
                    center.resetBinding(for: action)
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.caption2)
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .help("恢复默认 (\(action.defaultBinding.displayString))")
            }
        }
        .onDisappear {
            stopRecording()
        }
    }

    private func startRecording() {
        isRecording = true
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(kVK_Escape) {
                stopRecording()
                return nil
            }
            if let binding = HotKeyBinding.from(event: event) {
                center.setBinding(binding, for: action)
                stopRecording()
                return nil
            }
            return event
        }
    }

    private func stopRecording() {
        isRecording = false
        if let localMonitor {
            NSEvent.removeMonitor(localMonitor)
            self.localMonitor = nil
        }
    }
}
