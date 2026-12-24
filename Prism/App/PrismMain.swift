import AppKit
import SwiftUI

@main
struct PrismMainApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            PrismWorkspaceView(initialSection: .settings)
        }
    }
}
