import AppKit
import SwiftUI

/// Central Finder double-click & drag-and-drop file dispatcher routing Images, PDFs, and Archives
/// into Prism's native modules.
@MainActor
public enum AppFileRouter {
    public static func routeOpen(urls: [URL]) {
        for url in urls {
            switch FileAssociationManager.classifyFileCategory(for: url) {
            case .images:
                ImageViewerCoordinator.shared.openImage(at: url)
            case .pdf:
                PDFToolkitCoordinator.shared.openDocument(at: url)
            case .archives:
                ArchiveCoordinator.shared.handleOpenArchive(at: url)
            case .none:
                if url.hasDirectoryPath {
                    ArchiveCoordinator.shared.openBrowserWindow(archiveURL: nil)
                }
            }
        }
    }
}

/// Unit-testable `prism://` URL scheme parser & automation dispatcher (Raycast / Alfred / AppleScript / Shortcuts).
public enum PrismURLRouter {
    public enum Action: Equatable, Sendable {
        case captureArea
        case captureWindow
        case captureFullScreen
        case captureOCR
        case captureTranslate
        case toggleRecorder
        case toggleClipboard
        case toggleMouseScroll
        case triggerBreak
        case togglePomodoro
        case openCaptureGallery
        case checkAndInstallUpdate
        case openWorkspace(PrismWorkspaceSection)
    }

    public static func parseAction(from url: URL) -> Action? {
        guard url.scheme?.lowercased() == "prism" else { return nil }
        let host = (url.host ?? "").lowercased()
        let pathParts = url.pathComponents
            .map { $0.lowercased() }
            .filter { $0 != "/" && !$0.isEmpty }
        let sub = pathParts.first ?? ""

        switch host {
        case "capture":
            switch sub {
            case "window": return .captureWindow
            case "fullscreen", "full": return .captureFullScreen
            case "ocr": return .captureOCR
            case "translate": return .captureTranslate
            case "gallery", "history": return .openCaptureGallery
            default: return .captureArea
            }
        case "gallery", "history":
            return .openCaptureGallery
        case "update", "upgrade":
            return .checkAndInstallUpdate
        case "translate":
            return .captureTranslate
        case "ocr":
            return .captureOCR
        case "record", "recorder":
            return .toggleRecorder
        case "clipboard":
            return .toggleClipboard
        case "scroll", "mousescroll":
            return .toggleMouseScroll
        case "break", "rest":
            return .triggerBreak
        case "pomodoro", "focus":
            return .togglePomodoro
        case "settings", "preferences":
            return .openWorkspace(.settings)
        case "workspace":
            return .openWorkspace(.wellness)
        default:
            return nil
        }
    }
}

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var menuBarPanel: LiquidGlassPanel?
    private var workspaceWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var outsideClickMonitor: Any?
    private var appearanceObservation: NSKeyValueObservation?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil {
            return
        }
        NSApp.servicesProvider = self
        setupStatusBarItem()
        observeSystemAppearanceForAdaptiveIcon()
        bindGlobalHotKeys()
        syncAllBackgroundModules()

        PrismSettings.shared.onModuleToggle = { [weak self] in
            self?.syncAllBackgroundModules()
        }
        ClipboardService.shared.onOpenSettings = { [weak self] in
            self?.openMainWorkspace(section: .settings)
        }
        CommandPaletteCoordinator.shared.onOpenWorkspaceSection = { [weak self] section in
            self?.openMainWorkspace(section: section)
        }
        WellnessCoordinator.shared.onMenuBarTitleChanged = { [weak self] badgeText in
            self?.updateStatusItemBadge(badgeText)
        }

        // Restore persisted desktop pins & recover any interrupted fragmented screen recordings
        PinnedImageManager.shared.restorePersistedSessionIfEnabled()
        ScreenRecorderEngine.shared.scanAndRecoverOrphanedRecordingsOnLaunch()

        GitHubUpdateChecker.shared.checkOnLaunchIfEnabled()

        if !PrismSettings.shared.hasCompletedOnboarding {
            presentOnboardingWindow()
        }
    }

    private func observeSystemAppearanceForAdaptiveIcon() {
        applyAdaptiveDockIcon(for: NSApp.effectiveAppearance)
        appearanceObservation = NSApp.observe(\.effectiveAppearance, options: [.new]) { [weak self] app, _ in
            let appearance = app.effectiveAppearance
            Task { @MainActor in
                self?.applyAdaptiveDockIcon(for: appearance)
            }
        }
    }

    private func applyAdaptiveDockIcon(for appearance: NSAppearance) {
        let isDark = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if isDark, let darkIcon = NSImage(named: "PrismDockIconDark") {
            NSApp.applicationIconImage = darkIcon
        } else {
            NSApp.applicationIconImage = nil
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        var fileURLs: [URL] = []
        for url in urls {
            if url.scheme?.lowercased() == "prism" {
                handlePrismURL(url)
            } else {
                fileURLs.append(url)
            }
        }
        if !fileURLs.isEmpty {
            AppFileRouter.routeOpen(urls: fileURLs)
        }
    }

    private func handlePrismURL(_ url: URL) {
        guard let action = PrismURLRouter.parseAction(from: url) else { return }
        switch action {
        case .captureArea:
            ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
        case .captureWindow:
            ScreenshotCoordinator.shared.startCapture(mode: .interactiveWindow)
        case .captureFullScreen:
            ScreenshotCoordinator.shared.startCapture(mode: .fullScreen)
        case .captureOCR:
            ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
        case .captureTranslate:
            ScreenshotCoordinator.shared.startCapture(mode: .interactiveTranslate)
        case .toggleRecorder:
            ScreenRecorderEngine.shared.toggleRecording()
        case .toggleClipboard:
            ClipboardService.shared.toggleQuickPanel()
        case .toggleMouseScroll:
            if !PrismSettings.shared.isMouseScrollEnabled {
                PrismSettings.shared.isMouseScrollEnabled = true
                MouseScrollEngine.shared.isTemporarilyPaused = false
            } else {
                MouseScrollEngine.shared.isTemporarilyPaused.toggle()
            }
        case .triggerBreak:
            WellnessCoordinator.shared.triggerBreakNow(kind: .micro)
        case .togglePomodoro:
            WellnessCoordinator.shared.toggleFocusPomodoro()
        case .openCaptureGallery:
            CaptureHistoryManager.shared.openGalleryWindow()
        case .checkAndInstallUpdate:
            openMainWorkspace(section: .settings)
            Task {
                await GitHubUpdateChecker.shared.checkForUpdates(userInitiated: true, installImmediatelyIfFound: true)
            }
        case .openWorkspace(let section):
            openMainWorkspace(section: section)
        }
    }

    // MARK: - Finder Right-Click NSServices Handlers

    @objc public func extractWithPrism(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let urls = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty else {
            return
        }
        Task { @MainActor in
            for url in urls {
                if let extracted = try? await ArchiveEngine.extractSmartly(archiveURL: url) {
                    NSWorkspace.shared.activateFileViewerSelecting([extracted])
                } else {
                    ArchiveCoordinator.shared.openBrowserWindow(archiveURL: url)
                }
            }
        }
    }

    @objc public func compressWithPrism(
        _ pboard: NSPasteboard,
        userData: String?,
        error: AutoreleasingUnsafeMutablePointer<NSString?>
    ) {
        guard let urls = pboard.readObjects(forClasses: [NSURL.self], options: nil) as? [URL], !urls.isEmpty else {
            return
        }
        let parent = urls[0].deletingLastPathComponent()
        let baseName = urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : "Prism-Archive"
        let outURL = parent.appendingPathComponent("\(baseName).zip")
        let stripMeta = PrismSettings.shared.stripMacMetadataOnCompress
        Task { @MainActor in
            if (try? await ArchiveEngine.createCleanArchive(
                sources: urls,
                destinationURL: outURL,
                format: .zip,
                stripMacMetadata: stripMeta
            )) != nil {
                NSWorkspace.shared.activateFileViewerSelecting([outURL])
            }
        }
    }

    public func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    // MARK: - Modular Background Lifecycle

    private func syncAllBackgroundModules() {
        ClipboardService.shared.syncRunningState()
        WellnessCoordinator.shared.syncRunningState()
        MouseScrollEngine.shared.syncRunningState()
        GlobalHotKeyCenter.shared.installDefaultShortcuts()
    }

    private func bindGlobalHotKeys() {
        GlobalHotKeyCenter.shared.onTrigger = { action in
            switch action {
            case .captureArea:
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea)
            case .captureWindow:
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveWindow)
            case .captureOCR:
                ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR)
            case .toggleRecorder:
                ScreenRecorderEngine.shared.toggleRecording()
            case .toggleClipboard:
                ClipboardService.shared.toggleQuickPanel()
            case .pasteNextInStack:
                ClipboardService.shared.pasteNextFromStack()
            case .triggerBreak:
                WellnessCoordinator.shared.triggerBreakNow(kind: .micro)
            case .commandPalette:
                CommandPaletteCoordinator.shared.toggle()
            }
        }
    }

    // MARK: - Menu Bar NSStatusItem + LiquidGlassPanel Popover

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "prism.fill", accessibilityDescription: "Prism")
                ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Prism")
            img?.isTemplate = true
            button.image = img
            button.imagePosition = .imageLeading
            button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .medium)
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
    }

    private func updateStatusItemBadge(_ badgeText: String?) {
        guard let button = statusItem?.button else { return }
        if let text = badgeText, !text.isEmpty {
            button.title = " \(text)"
            button.imagePosition = .imageLeading
        } else {
            button.title = ""
            button.imagePosition = .imageOnly
        }
    }

    @objc private func handleStatusItemClick(_ sender: Any?) {
        if let event = NSApp.currentEvent, event.type == .rightMouseUp {
            closeMenuBarHub()
            showStatusBarRightClickMenu()
            return
        }
        toggleMenuBarHub(sender)
    }

    private func showStatusBarRightClickMenu() {
        guard let item = statusItem else { return }
        let menu = NSMenu(title: "Prism 快捷菜单")

        menu.addItem(makeMenuItem("全能区域截图 / 标注 / 录屏", action: #selector(menuCaptureArea)))
        if ScreenshotCoordinator.shared.lastCapturedRect != nil {
            menu.addItem(makeMenuItem("重截上一次区域", action: #selector(menuCaptureLastArea)))
        }
        menu.addItem(makeMenuItem("窗口吸附截图", action: #selector(menuCaptureWindow)))
        menu.addItem(makeMenuItem("全屏立即截图", action: #selector(menuCaptureFullScreen)))
        menu.addItem(makeMenuItem("框选离线 OCR 识字", action: #selector(menuCaptureOCR)))
        menu.addItem(makeMenuItem("框选离线截图翻译", action: #selector(menuCaptureTranslate)))
        menu.addItem(.separator())

        menu.addItem(makeMenuItem("将剪贴板图片 / 文字贴图到桌面", action: #selector(menuPinClipboard)))
        if PinnedImageManager.shared.lastClosedImage != nil {
            menu.addItem(makeMenuItem("恢复最近关闭的贴图", action: #selector(menuRestoreLastPin)))
        }
        if !PinnedImageManager.shared.activePanels.isEmpty {
            let title = PinnedImageManager.shared.allHidden ? "显示全部置顶贴图" : "隐藏全部置顶贴图"
            menu.addItem(makeMenuItem(title, action: #selector(menuToggleAllPins)))
            menu.addItem(makeMenuItem("关闭全部置顶贴图", action: #selector(menuCloseAllPins)))
        }
        menu.addItem(.separator())

        let recTitle = ScreenRecorderEngine.shared.isRecording ? "停止当前录屏" : "开始全屏高清录屏"
        menu.addItem(makeMenuItem(recTitle, action: #selector(menuToggleRecord)))
        let scrollTitle: String = {
            if !PrismSettings.shared.isMouseScrollEnabled { return "启用鼠标滚轮增强" }
            return MouseScrollEngine.shared.isTemporarilyPaused ? "恢复鼠标滚轮增强" : "暂停鼠标滚轮增强"
        }()
        menu.addItem(makeMenuItem(scrollTitle, action: #selector(menuToggleMouseScroll)))
        let pomoTitle = WellnessCoordinator.shared.isPomodoroActive ? "结束当前专注番茄钟" : "开启 25 分钟专注番茄钟"
        menu.addItem(makeMenuItem(pomoTitle, action: #selector(menuTogglePomodoro)))
        menu.addItem(makeMenuItem("剪贴板历史中心", action: #selector(menuOpenClipboard)))
        menu.addItem(makeMenuItem("全局命令面板 (⌘⇧P)", action: #selector(menuCommandPalette)))
        menu.addItem(.separator())

        menu.addItem(makeMenuItem("打开 Prism 主工作台", action: #selector(menuOpenWorkspace)))
        menu.addItem(makeMenuItem("最近截图暂存画廊", action: #selector(menuOpenCaptureGallery)))
        menu.addItem(makeMenuItem("检查更新并自动覆盖安装...", action: #selector(menuCheckAndInstallUpdate)))
        menu.addItem(makeMenuItem("模块开关、快捷键与偏好设置...", action: #selector(menuOpenSettings)))
        menu.addItem(.separator())
        menu.addItem(makeMenuItem("退出 Prism", action: #selector(menuQuit)))

        item.menu = menu
        item.button?.performClick(nil)
        item.menu = nil
    }

    private func makeMenuItem(_ title: String, action: Selector) -> NSMenuItem {
        let m = NSMenuItem(title: title, action: action, keyEquivalent: "")
        m.target = self
        return m
    }

    @objc private func menuCaptureArea() { ScreenshotCoordinator.shared.startCapture(mode: .interactiveArea) }
    @objc private func menuCaptureLastArea() { ScreenshotCoordinator.shared.startCapture(mode: .lastArea) }
    @objc private func menuCaptureWindow() { ScreenshotCoordinator.shared.startCapture(mode: .interactiveWindow) }
    @objc private func menuCaptureFullScreen() { ScreenshotCoordinator.shared.startCapture(mode: .fullScreen) }
    @objc private func menuCaptureOCR() { ScreenshotCoordinator.shared.startCapture(mode: .interactiveOCR) }
    @objc private func menuCaptureTranslate() { ScreenshotCoordinator.shared.startCapture(mode: .interactiveTranslate) }
    @objc private func menuPinClipboard() { PinnedImageManager.shared.pinCurrentClipboardImage() }
    @objc private func menuRestoreLastPin() { PinnedImageManager.shared.restoreLastClosedPin() }
    @objc private func menuToggleAllPins() { PinnedImageManager.shared.toggleHideShowAll() }
    @objc private func menuCloseAllPins() { PinnedImageManager.shared.closeAll() }
    @objc private func menuToggleRecord() { ScreenRecorderEngine.shared.toggleRecording() }
    @objc private func menuToggleMouseScroll() {
        if !PrismSettings.shared.isMouseScrollEnabled {
            PrismSettings.shared.isMouseScrollEnabled = true
            MouseScrollEngine.shared.isTemporarilyPaused = false
        } else {
            MouseScrollEngine.shared.isTemporarilyPaused.toggle()
        }
    }
    @objc private func menuTogglePomodoro() { WellnessCoordinator.shared.toggleFocusPomodoro() }
    @objc private func menuOpenClipboard() { ClipboardService.shared.toggleQuickPanel() }
    @objc private func menuCommandPalette() { CommandPaletteCoordinator.shared.toggle() }
    @objc private func menuOpenWorkspace() { openMainWorkspace(section: .wellness) }
    @objc private func menuOpenCaptureGallery() { CaptureHistoryManager.shared.openGalleryWindow() }
    @objc private func menuCheckAndInstallUpdate() {
        openMainWorkspace(section: .settings)
        Task {
            await GitHubUpdateChecker.shared.checkForUpdates(userInitiated: true, installImmediatelyIfFound: true)
        }
    }
    @objc private func menuOpenSettings() { openMainWorkspace(section: .settings) }
    @objc private func menuQuit() { NSApplication.shared.terminate(nil) }

    @objc private func toggleMenuBarHub(_ sender: Any?) {
        if let panel = menuBarPanel, panel.isVisible {
            closeMenuBarHub()
            return
        }

        guard let button = statusItem?.button,
              let btnWindow = button.window else { return }
        let btnRectInScreen = btnWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let panelSize = NSSize(width: 376, height: 552)
        let origin = CGPoint(
            x: btnRectInScreen.midX - panelSize.width / 2,
            y: btnRectInScreen.minY - panelSize.height - 8
        )

        let panel = LiquidGlassPanel(
            contentRect: NSRect(origin: origin, size: panelSize),
            cornerRadius: 20,
            glassStyle: .regular,
            activatesApp: false,
            level: .popUpMenu
        ) {
            MenuBarHubView(
                onOpenWorkspace: { [weak self] section in
                    self?.openMainWorkspace(section: section)
                },
                onDismissHub: { [weak self] in
                    self?.closeMenuBarHub()
                }
            )
        }
        menuBarPanel = panel
        panel.orderFrontRegardless()

        outsideClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in
                self?.closeMenuBarHub()
            }
        }
    }

    private func closeMenuBarHub() {
        menuBarPanel?.orderOut(nil)
        if let outsideClickMonitor {
            NSEvent.removeMonitor(outsideClickMonitor)
            self.outsideClickMonitor = nil
        }
    }

    // MARK: - Regular Windows (Workspace & Guided Takeover Onboarding)

    public func openMainWorkspace(section: PrismWorkspaceSection = .wellness) {
        if let existing = workspaceWindow {
            existing.contentViewController = NSHostingController(rootView: PrismWorkspaceView(initialSection: section))
            DockPolicyCoordinator.shared.registerRegularWindow(existing)
            return
        }
        let vc = NSHostingController(rootView: PrismWorkspaceView(initialSection: section))
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism — macOS 26 原生效率工作台"
        win.styleMask = [.titled, .closable, .resizable, .miniaturizable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 1060, height: 700))
        win.center()
        win.setFrameAutosaveName("PrismMainWorkspaceWindow")
        win.delegate = self
        workspaceWindow = win
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }

    public func presentOnboardingWindow() {
        if let existing = onboardingWindow {
            DockPolicyCoordinator.shared.registerRegularWindow(existing)
            return
        }
        let root = OnboardingTakeoverView { [weak self] in
            self?.onboardingWindow?.close()
            self?.onboardingWindow = nil
        }
        let vc = NSHostingController(rootView: root)
        let win = NSWindow(contentViewController: vc)
        win.title = "Prism 初始引导 — 默认打开方式一键接管"
        win.styleMask = [.titled, .closable, .fullSizeContentView]
        win.setContentSize(NSSize(width: 680, height: 560))
        win.center()
        win.delegate = self
        onboardingWindow = win
        DockPolicyCoordinator.shared.registerRegularWindow(win)
    }

    public func windowWillClose(_ notification: Notification) {
        guard let win = notification.object as? NSWindow else { return }
        if win === workspaceWindow {
            workspaceWindow = nil
        } else if win === onboardingWindow {
            onboardingWindow = nil
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(50))
            DockPolicyCoordinator.shared.unregisterRegularWindow(win)
        }
    }
}
