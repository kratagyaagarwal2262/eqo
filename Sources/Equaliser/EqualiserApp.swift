import AppKit
import SwiftUI

/// Menu bar only (LSUIElement in Info.plist): no Dock icon, no main window.
/// `StatusBarController` owns the menu bar icon and the glass panel beneath it.
@main
struct EqualiserApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        Settings { EmptyView() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private var model: EqualiserModel?
    private var statusBar: StatusBarController?

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = EqualiserModel()
        self.model = model
        statusBar = StatusBarController(model: model)
    }
}
