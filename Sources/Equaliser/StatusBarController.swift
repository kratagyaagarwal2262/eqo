import AppKit
import SwiftUI

/// A borderless, non-activating panel that can still take keyboard focus (for the
/// profile name and headphone search fields) without pulling the app to the front.
final class GlassPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// Owns the menu bar icon and the glass panel that drops down directly beneath it,
/// Control Center style. Left-click toggles the panel; right-click shows a quick menu.
@MainActor
final class StatusBarController: NSObject, NSWindowDelegate {
    private let model: EqualiserModel
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let panel: GlassPanel
    private var clickMonitor: Any?
    private var keyMonitor: Any?
    /// Where the panel hangs from: just under the icon.
    private var anchor = NSPoint.zero
    private var screenFrame = NSRect.zero

    /// Gap between the menu bar and the panel, matching Control Center.
    private let gap: CGFloat = 6
    private let screenMargin: CGFloat = 8

    init(model: EqualiserModel) {
        self.model = model
        panel = GlassPanel(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 600),
            styleMask: [.borderless, .nonactivatingPanel, .fullSizeContentView],
            backing: .buffered,
            defer: true
        )
        super.init()

        let hosting = NSHostingController(rootView: EqualiserView(model: model))
        hosting.view.wantsLayer = true
        hosting.view.layer?.backgroundColor = .clear
        panel.contentViewController = hosting
        panel.isFloatingPanel = true
        panel.level = .popUpMenu
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isMovable = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient, .ignoresCycle]
        panel.delegate = self

        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "slider.vertical.3", accessibilityDescription: "eqo")
            button.target = self
            button.action = #selector(statusItemClicked(_:))
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        updateIcon()
        observeEnabled()
    }

    // MARK: Icon

    private func updateIcon() {
        statusItem.button?.appearsDisabled = !model.isEnabled
        statusItem.button?.toolTip = model.isEnabled ? "eqo — \(model.activeProfile.name)" : "eqo (off)"
    }

    private func observeEnabled() {
        withObservationTracking {
            _ = model.isEnabled
            _ = model.activeProfile.name
        } onChange: { [weak self] in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    self?.updateIcon()
                    self?.observeEnabled()
                }
            }
        }
    }

    // MARK: Clicks

    @objc private func statusItemClicked(_ sender: NSStatusBarButton) {
        let event = NSApp.currentEvent
        if event?.type == .rightMouseUp || event?.modifierFlags.contains(.control) == true {
            closePanel()
            showQuickMenu()
        } else {
            panel.isVisible ? closePanel() : openPanel()
        }
    }

    // MARK: Panel

    func openPanel() {
        if panel.isVisible && clickMonitor != nil {
            panel.alphaValue = 1
            panel.makeKeyAndOrderFront(nil)
            return
        }
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor); self.clickMonitor = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }

        guard let button = statusItem.button, let buttonWindow = button.window else { return }
        let iconRect = buttonWindow.convertToScreen(button.convert(button.bounds, to: nil))
        let screen = buttonWindow.screen ?? NSScreen.main
        screenFrame = screen?.visibleFrame ?? .zero
        anchor = NSPoint(x: iconRect.midX, y: iconRect.minY - gap)

        let size = panel.contentViewController?.view.fittingSize ?? panel.frame.size
        place(size: size)

        panel.alphaValue = 0
        panel.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.15
            panel.animator().alphaValue = 1
        }
        button.highlight(true)

        // Close on any click outside the app (other apps, the desktop, other menu bar items).
        clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown, .otherMouseDown]) {
            [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.model.isPresentingExternalUI, NSApp.modalWindow == nil else { return }
                self.closePanel()
            }
        }
        // Escape closes share/import mode or the panel, unless a text field is using it.
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.keyCode == 53 else { return event }
            let handled = MainActor.assumeIsolated { () -> Bool in
                guard let self, !(self.panel.firstResponder is NSTextView) else { return false }
                if self.model.panelMode != .equaliser {
                    self.model.closeShareOrImport()
                } else {
                    self.closePanel()
                }
                return true
            }
            return handled ? nil : event
        }
    }

    private func closePanel() {
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        clickMonitor = nil
        keyMonitor = nil
        statusItem.button?.highlight(false)
        guard panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = 0.1
            panel.animator().alphaValue = 0
        }, completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.panel.alphaValue == 0 else { return }
                self.panel.orderOut(nil)
            }
        })
    }

    /// Centres the panel under the icon, keeps it on screen, and hangs it from the menu bar.
    private func place(size: NSSize) {
        var x = anchor.x - size.width / 2
        x = min(max(x, screenFrame.minX + screenMargin), screenFrame.maxX - size.width - screenMargin)
        panel.setFrame(NSRect(x: x, y: anchor.y - size.height, width: size.width, height: size.height), display: true)
    }

    /// The content grows and shrinks (search results, loudness options); keep the top edge pinned.
    func windowDidResize(_ notification: Notification) {
        guard panel.isVisible, abs(panel.frame.maxY - anchor.y) > 0.5 || panel.frame.minX < screenFrame.minX else { return }
        place(size: panel.frame.size)
    }

    // MARK: Quick menu

    private func showQuickMenu() {
        guard let button = statusItem.button else { return }
        let menu = NSMenu()

        let power = NSMenuItem(title: "eqo", action: #selector(toggleEnabled), keyEquivalent: "")
        power.target = self
        power.state = model.isEnabled ? .on : .off
        menu.addItem(power)

        menu.addItem(.separator())
        menu.addItem(NSMenuItem.sectionHeader(title: "Profile"))
        for profile in model.profiles {
            let item = NSMenuItem(title: profile.name, action: #selector(selectProfile(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = profile.id
            item.state = profile.id == model.activeProfileID ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let share = NSMenuItem(title: "Share Profile…", action: #selector(shareFromMenu), keyEquivalent: "")
        share.target = self
        menu.addItem(share)
        let importItem = NSMenuItem(title: "Import Profile…", action: #selector(importFromMenu), keyEquivalent: "")
        importItem.target = self
        menu.addItem(importItem)

        menu.addItem(.separator())
        let open = NSMenuItem(title: "Open eqo…", action: #selector(openFromMenu), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        let quit = NSMenuItem(title: "Quit eqo", action: #selector(quit), keyEquivalent: "q")
        quit.target = self
        menu.addItem(quit)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 5), in: button)
    }

    @objc private func toggleEnabled() { model.isEnabled.toggle() }

    @objc private func selectProfile(_ item: NSMenuItem) {
        if let id = item.representedObject as? UUID { model.selectProfile(id) }
    }

    @objc private func shareFromMenu() {
        model.openShare()
        openPanel()
    }

    @objc private func importFromMenu() {
        model.openImport()
        openPanel()
    }

    @objc private func openFromMenu() { openPanel() }

    @objc private func quit() { model.quit() }
}
