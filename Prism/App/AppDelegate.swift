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
            button.action = #selector(toggleMenuBarHub(_:))
        }
        self.statusItem = item
    }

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
