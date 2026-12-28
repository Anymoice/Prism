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

@MainActor
public final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private var statusItem: NSStatusItem?
    private var menuBarPanel: LiquidGlassPanel?
    private var workspaceWindow: NSWindow?
    private var onboardingWindow: NSWindow?
    private var outsideClickMonitor: Any?

    public func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusBarItem()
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
        GitHubUpdateChecker.shared.checkOnLaunchIfEnabled()

        if !PrismSettings.shared.hasCompletedOnboarding {
            presentOnboardingWindow()
        }
    }

    public func application(_ application: NSApplication, open urls: [URL]) {
        AppFileRouter.routeOpen(urls: urls)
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
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "prism.fill", accessibilityDescription: "Prism")
                ?? NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Prism")
            img?.isTemplate = true
            button.image = img
            button.target = self
            button.action = #selector(handleStatusItemClick(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        self.statusItem = item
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
        menu.addItem(makeMenuItem("剪贴板历史中心", action: #selector(menuOpenClipboard)))
        menu.addItem(makeMenuItem("全局命令面板 (⌘⇧P)", action: #selector(menuCommandPalette)))
        menu.addItem(.separator())

        menu.addItem(makeMenuItem("打开 Prism 主工作台", action: #selector(menuOpenWorkspace)))
        menu.addItem(makeMenuItem("模块开关、快捷键与检查更新...", action: #selector(menuOpenSettings)))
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
    @objc private func menuPinClipboard() { PinnedImageManager.shared.pinCurrentClipboardImage() }
    @objc private func menuRestoreLastPin() { PinnedImageManager.shared.restoreLastClosedPin() }
    @objc private func menuToggleAllPins() { PinnedImageManager.shared.toggleHideShowAll() }
    @objc private func menuCloseAllPins() { PinnedImageManager.shared.closeAll() }
    @objc private func menuToggleRecord() { ScreenRecorderEngine.shared.toggleRecording() }
    @objc private func menuOpenClipboard() { ClipboardService.shared.toggleQuickPanel() }
    @objc private func menuCommandPalette() { CommandPaletteCoordinator.shared.toggle() }
    @objc private func menuOpenWorkspace() { openMainWorkspace(section: .wellness) }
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
        let panelSize = NSSize(width: 356, height: 520)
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
