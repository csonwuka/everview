import AppKit
import SwiftUI

/// App entry point.
///
/// Everview has no regular windows: everything lives in the menu bar panel created by
/// `StatusItemController`. SwiftUI still needs at least one scene, so an empty Settings scene is
/// declared and its menu command (⌘,) removed.
@main
struct EverviewApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings {
            EmptyView()
        }
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

/// Creates the app state and the menu bar item once the app has launched.
@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var app: AppState?
    private var statusItem: StatusItemController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let app = AppState()
        self.app = app
        statusItem = StatusItemController(app: app)
    }
}
