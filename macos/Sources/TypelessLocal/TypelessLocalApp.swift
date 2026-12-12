import AppKit
import SwiftUI

@main
struct TypelessLocalMain {
    static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.regular)
        app.run()
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    private let appState = AppState()
    private var statusItem: NSStatusItem!
    private var popover: NSPopover!
    private var mainWindow: NSWindow?

    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        appState.onOpenMainWindow = { [weak self] in
            self?.openMainWindow()
        }
        appState.onStatusIconNeedsUpdate = { [weak self] in
            self?.updateStatusItemIcon()
        }
        appState.boot()
        updateStatusItemIcon()

        // Always show main window on launch so the app is immediately easy to find
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
            self.openMainWindow()
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        appState.shutdown()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openMainWindow()
        return true
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.image = makeBrandMenuBarImage(loading: false)
            button.action = #selector(togglePopover(_:))
            button.target = self
        }

        popover = NSPopover()
        popover.contentSize = NSSize(width: 336, height: 420)
        popover.behavior = .transient
        popover.animates = true
        popover.contentViewController = NSHostingController(rootView: MenuBarView(appState: appState))
    }

    /// Custom minimal "T✦" monochrome template icon for the macOS menu bar (distinct from Apple Voice Control)
    private func makeBrandMenuBarImage(loading: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        let image = NSImage(size: size, flipped: false) { _ in
            let color = NSColor.labelColor
            color.setFill()
            color.setStroke()

            // Rounded "T" top bar & stem
            let topBar = NSBezierPath(roundedRect: NSRect(x: 2.0, y: 12.2, width: 10.6, height: 2.5), xRadius: 1.1, yRadius: 1.1)
            let stem = NSBezierPath(roundedRect: NSRect(x: 6.0, y: 3.0, width: 2.6, height: 10.2), xRadius: 1.1, yRadius: 1.1)
            topBar.fill()
            stem.fill()

            // 4-point sparkle star ✦ at bottom-right
            let cx: CGFloat = 14.0
            let cy: CGFloat = loading ? 6.0 : 7.0
            let o: CGFloat = 3.1
            let i: CGFloat = 0.85
            let star = NSBezierPath()
            star.move(to: NSPoint(x: cx, y: cy + o))
            star.line(to: NSPoint(x: cx + i, y: cy + i))
            star.line(to: NSPoint(x: cx + o, y: cy))
            star.line(to: NSPoint(x: cx + i, y: cy - i))
            star.line(to: NSPoint(x: cx, y: cy - o))
            star.line(to: NSPoint(x: cx - i, y: cy - i))
            star.line(to: NSPoint(x: cx - o, y: cy))
            star.line(to: NSPoint(x: cx - i, y: cy + i))
            star.close()
            star.fill()
            return true
        }
        image.isTemplate = true
        return image
    }

    private func updateStatusItemIcon() {
        guard let button = statusItem?.button else { return }

        switch appState.phase {
        case .recording:
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let img = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Recording")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            button.image = img
        case .transcribing, .polishing:
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let img = NSImage(systemSymbolName: "sparkles", accessibilityDescription: "Processing")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            button.image = img
        case .error:
            let config = NSImage.SymbolConfiguration(pointSize: 14, weight: .medium)
            let img = NSImage(systemSymbolName: "exclamationmark.circle", accessibilityDescription: "Error")?
                .withSymbolConfiguration(config)
            img?.isTemplate = true
            button.image = img
        default:
            let ready = appState.engine.isConnected && appState.engine.health?.asrLoaded == true
            button.image = makeBrandMenuBarImage(loading: !ready)
        }
    }

    @objc private func togglePopover(_ sender: AnyObject?) {
        guard let button = statusItem.button else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            popover.contentViewController?.view.window?.makeKey()
        }
    }

    func openMainWindow() {
        popover.performClose(nil)

        if mainWindow == nil {
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 820, height: 580),
                styleMask: [.titled, .closable, .miniaturizable, .resizable],
                backing: .buffered,
                defer: false
            )
            window.title = "Typeless Local — 本地离线中英语音输入"
            window.center()
            window.isReleasedWhenClosed = false
            window.delegate = self
            window.contentView = NSHostingView(rootView: MainWindowView(appState: appState))
            self.mainWindow = window
        }

        NSApp.setActivationPolicy(.regular)
        mainWindow?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        // Keep Dock icon visible so the user can always click it to reopen the window
    }
}
