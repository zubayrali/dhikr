import AppKit
import SwiftUI

/// The ambient menu-bar popover. AppKit owns the balloon, arrow, material,
/// corners, and shadow; the SwiftUI content stays transparent inside it.
@MainActor
final class AmbientPanel: NSObject, NSPopoverDelegate {

    private let popover = NSPopover()
    private let host = NSHostingController(rootView: AnyView(EmptyView()))
    /// screen rect of the status item at show time — clicks there are the
    /// toggle itself, handled by the button action, not by dismissal
    private var statusItemRect: NSRect?
    private var globalClickMonitor: Any?
    private var localClickMonitor: Any?
    private var keyMonitor: Any?
    private var resignObserver: NSObjectProtocol?

    var isShowing: Bool { popover.isShown }

    /// space key counts — forwarded from the popover's key monitor
    var onSpace: (() -> Void)?
    /// the caller decides whether space currently means "tap" — only active
    /// sessions should consume it, never the idle picker
    var shouldHandleSpace: (() -> Bool)?

    override init() {
        super.init()
        popover.animates = true
        // Application-defined keeps the panel alive while a submenu (the input
        // device picker) is tracked; the monitors below provide the standard
        // outside-click dismissal contract instead.
        popover.behavior = .applicationDefined
        // macOS 26 lays full-size popover content out correctly, including the
        // arrow-safe area. Older versions misplace it, so they keep AppKit's
        // inset content and native material untouched.
        if #available(macOS 26.0, *) {
            popover.hasFullSizeContent = true
        }
        popover.delegate = self
        host.sizingOptions = .preferredContentSize
        popover.contentViewController = host
    }

    func toggle<Content: View>(below statusItem: NSStatusItem?, content: (NSScreen?) -> Content) {
        if isShowing { close(); return }
        show(below: statusItem, content: content)
    }

    func show<Content: View>(below statusItem: NSStatusItem?, content: (NSScreen?) -> Content) {
        guard let button = statusItem?.button else { return }
        if let window = button.window {
            statusItemRect = window.convertToScreen(button.convert(button.bounds, to: nil))
        } else {
            statusItemRect = nil
        }

        teardownMonitors()

        let anchorScreen = button.window?.screen ?? NSScreen.main
        host.rootView = AnyView(content(anchorScreen))

        NSApp.activate()
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)

        if let window = host.view.window {
            configurePopoverWindow(window)
            window.makeKey()
            // Never hand initial focus to the first text field. Space remains a
            // session shortcut, and opening the popover must never produce a
            // blue search-field focus ring.
            window.makeFirstResponder(nil)
        }

        installMonitors()
    }

    func close() {
        guard popover.isShown else {
            teardownMonitors()
            return
        }
        popover.performClose(nil)
    }

    // MARK: - dismissal and keyboard

    private func installMonitors() {
        globalClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }

        localClickMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            Task { @MainActor in
                guard let self, self.shouldCloseForLocalMouseDown(event) else { return }
                self.close()
            }
            return event
        }

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return self.handleKeyDown(event)
        }

        resignObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didResignActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.close() }
        }
    }

    private func teardownMonitors() {
        if let globalClickMonitor { NSEvent.removeMonitor(globalClickMonitor); self.globalClickMonitor = nil }
        if let localClickMonitor { NSEvent.removeMonitor(localClickMonitor); self.localClickMonitor = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
        if let resignObserver { NotificationCenter.default.removeObserver(resignObserver); self.resignObserver = nil }
    }

    private func configurePopoverWindow(_ window: NSWindow) {
        window.collectionBehavior.insert([.fullScreenAuxiliary, .canJoinAllSpaces])
        if let panel = window as? NSPanel {
            panel.hidesOnDeactivate = false
        }
    }

    private func shouldCloseForLocalMouseDown(_ event: NSEvent) -> Bool {
        guard popover.isShown,
              let popoverWindow = popover.contentViewController?.view.window else { return false }
        if event.window === popoverWindow { return false }

        // A menu opened from inside the popover (notably the compact input-device
        // picker) is a separate window and often extends outside the balloon. It
        // is still part of the popover interaction, never an outside click.
        if let eventWindow = event.window,
           String(describing: type(of: eventWindow)).localizedCaseInsensitiveContains("menu") {
            return false
        }

        let point = NSEvent.mouseLocation
        if popoverWindow.frame.contains(point) { return false }
        if let rect = statusItemRect, rect.insetBy(dx: -4, dy: -4).contains(point) { return false }
        return true
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        guard popover.isShown,
              let window = popover.contentViewController?.view.window,
              event.window === window || NSApp.keyWindow === window else { return event }

        if event.keyCode == 53 {  // esc
            // While an input method is composing, Esc belongs to the composition.
            if (window.firstResponder as? NSTextView)?.hasMarkedText() == true { return event }
            close()
            return nil
        }

        let blockedModifiers: NSEvent.ModifierFlags = [.command, .control, .option]
        if event.keyCode == 49,  // space
           event.modifierFlags.intersection(blockedModifiers).isEmpty,
           shouldHandleSpace?() ?? true,
           !isTextEditingActive(in: window) {
            onSpace?()
            return nil
        }

        return event
    }

    private func isTextEditingActive(in window: NSWindow) -> Bool {
        guard let responder = window.firstResponder else { return false }
        if responder is NSTextView || responder is NSTextField { return true }
        guard let fieldEditor = window.fieldEditor(false, for: nil) else { return false }
        return responder === fieldEditor
    }

    func popoverDidClose(_ notification: Notification) {
        teardownMonitors()
        statusItemRect = nil
    }
}
