import AppKit

/// Dynamically switches Prism between a quiet menu-bar agent (`.accessory`)
/// and a regular Dock app (`.regular`) whenever standard document/workspace windows open or close.
@MainActor
public final class DockPolicyCoordinator {
    public static let shared = DockPolicyCoordinator()

    private var trackedWindows = NSHashTable<NSWindow>.weakObjects()

    private init() {}

    public func registerRegularWindow(_ window: NSWindow) {
        trackedWindows.add(window)
        refreshActivationPolicy()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    public func unregisterRegularWindow(_ window: NSWindow) {
        trackedWindows.remove(window)
        refreshActivationPolicy()
    }

    public func refreshActivationPolicy() {
        let hasVisibleRegularWindow = trackedWindows.allObjects.contains { win in
            win.isVisible && !(win is NSPanel)
        }
        let targetPolicy: NSApplication.ActivationPolicy = hasVisibleRegularWindow ? .regular : .accessory
        if NSApp.activationPolicy() != targetPolicy {
            NSApp.setActivationPolicy(targetPolicy)
        }
    }
}
