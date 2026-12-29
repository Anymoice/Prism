import AppIntents
import Foundation

/// System-wide macOS Shortcuts, Siri & Spotlight actions for Prism (`AppIntents` / `AppShortcutsProvider`).
public struct PrismCaptureAreaIntent: AppIntent {
    public static var title: LocalizedStringResource { "Prism 区域截图" }
    public static var description: IntentDescription { IntentDescription("唤起 Prism 多显示器冻帧选区截图与 16 项即时标注。") }
    public static var openAppWhenRun: Bool { true }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
        return .result()
    }
}

public struct PrismTranslateCaptureIntent: AppIntent {
    public static var title: LocalizedStringResource { "Prism 离线截图翻译" }
    public static var description: IntentDescription { IntentDescription("框选屏幕区域并调用本机离线神经引擎即时翻译。") }
    public static var openAppWhenRun: Bool { true }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        ScreenshotCoordinator.shared.startCapture(mode: .interactiveTranslate)
        return .result()
    }
}

public struct PrismToggleClipboardIntent: AppIntent {
    public static var title: LocalizedStringResource { "打开 Prism 剪贴板中心" }
    public static var description: IntentDescription { IntentDescription("呼出或隐藏 Prism 本地加密剪贴板与快捷短语面板。") }
    public static var openAppWhenRun: Bool { true }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        ClipboardService.shared.toggleQuickPanel()
        return .result()
    }
}

public struct PrismToggleMouseScrollIntent: AppIntent {
    public static var title: LocalizedStringResource { "切换 Prism 鼠标滚轮增强" }
    public static var description: IntentDescription { IntentDescription("启用、暂停或恢复 Prism 外接鼠标滚轮平滑反转引擎。") }
    public static var openAppWhenRun: Bool { false }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        if !PrismSettings.shared.isMouseScrollEnabled {
            PrismSettings.shared.isMouseScrollEnabled = true
            MouseScrollEngine.shared.isTemporarilyPaused = false
        } else {
            MouseScrollEngine.shared.isTemporarilyPaused.toggle()
        }
        return .result()
    }
}

public struct PrismTogglePomodoroIntent: AppIntent {
    public static var title: LocalizedStringResource { "切换 Prism 专注番茄钟" }
    public static var description: IntentDescription { IntentDescription("开启或结束顶部菜单栏实时倒计时专注番茄钟。") }
    public static var openAppWhenRun: Bool { false }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        WellnessCoordinator.shared.toggleFocusPomodoro()
        return .result()
    }
}

public struct PrismShortcutsProvider: AppShortcutsProvider {
    public static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PrismCaptureAreaIntent(),
            phrases: [
                "使用 \(.applicationName) 区域截图",
                "Capture area with \(.applicationName)"
            ],
            shortTitle: "区域截图",
            systemImageName: "crop"
        )
        AppShortcut(
            intent: PrismTranslateCaptureIntent(),
            phrases: [
                "使用 \(.applicationName) 截图翻译",
                "Translate screen with \(.applicationName)"
            ],
            shortTitle: "截图翻译",
            systemImageName: "character.bubble"
        )
        AppShortcut(
            intent: PrismToggleClipboardIntent(),
            phrases: [
                "打开 \(.applicationName) 剪贴板",
                "Open \(.applicationName) clipboard"
            ],
            shortTitle: "剪贴板中心",
            systemImageName: "doc.on.clipboard"
        )
        AppShortcut(
            intent: PrismToggleMouseScrollIntent(),
            phrases: [
                "切换 \(.applicationName) 鼠标滚轮增强",
                "Toggle \(.applicationName) mouse scroll"
            ],
            shortTitle: "滚轮增强开关",
            systemImageName: "computermouse.fill"
        )
        AppShortcut(
            intent: PrismTogglePomodoroIntent(),
            phrases: [
                "使用 \(.applicationName) 开启番茄钟",
                "Start Pomodoro with \(.applicationName)"
            ],
            shortTitle: "专注番茄钟",
            systemImageName: "timer"
        )
        AppShortcut(
            intent: PrismOpenCaptureGalleryIntent(),
            phrases: [
                "打开 \(.applicationName) 截图暂存画廊",
                "Open \(.applicationName) capture gallery"
            ],
            shortTitle: "截图暂存画廊",
            systemImageName: "photo.stack"
        )
    }
}

public struct PrismOpenCaptureGalleryIntent: AppIntent {
    public static var title: LocalizedStringResource { "打开 Prism 最近截图暂存画廊" }
    public static var description: IntentDescription { IntentDescription("呼出 Prism 最近 50 张本地截图画廊，支持二次标注、贴图与表格提取。") }
    public static var openAppWhenRun: Bool { true }

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        CaptureHistoryManager.shared.openGalleryWindow()
        return .result()
    }
}

public struct PrismSetFocusModePolicyIntent: AppIntent {
    public static var title: LocalizedStringResource { "设置 Prism 专注模式免打扰联动" }
    public static var description: IntentDescription { IntentDescription("与 macOS 专注模式自动化联动，开启或解除护眼休息遮罩免打扰顺延。") }
    public static var openAppWhenRun: Bool { false }

    @Parameter(title: "专注期间顺延护眼遮罩", default: true)
    public var deferBreaks: Bool

    public init() {}

    @MainActor
    public func perform() async throws -> some IntentResult {
        WellnessCoordinator.shared.focusModeDeferBreaks = deferBreaks
        return .result()
    }
}
