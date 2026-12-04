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
    private var pendingURLs: [URL] = []

    func applicationDidFinishLaunching(_ notification: Notification) {
        let model = EqualiserModel()
        let statusBar = StatusBarController(model: model)
        self.model = model
        self.statusBar = statusBar

        if let url = pendingURLs.first {
            pendingURLs.removeAll()
            model.stageImport(from: url)
            DispatchQueue.main.async {
                statusBar.openPanel()
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model, let statusBar else {
            pendingURLs.append(contentsOf: urls)
            return
        }
        guard let url = urls.first else { return }
        model.stageImport(from: url)
        statusBar.openPanel()
    }
}
