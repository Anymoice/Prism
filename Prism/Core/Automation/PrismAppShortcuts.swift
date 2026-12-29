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
    }
}
