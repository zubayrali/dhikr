import AppKit
import SwiftUI

/// The unified Dhikr window. It becomes a regular app while open so it behaves
/// like a real desktop window; close/minimize/hide only hide the surface, and
/// the visible flag follows those distinctions so window work can pause honestly.
@MainActor
final class MainWindowController: NSObject, NSWindowDelegate {
    private let sessionController: SessionController
    let model = MainWindowModel()
    private var window: NSWindow?
    private(set) var isOpen = false
    private var keepsAppRegular = false

    init(sessionController: SessionController) {
        self.sessionController = sessionController
        super.init()
        // ⌘H hides the app without closing or minimizing the window. Visibility
        // must follow that path too, not just windowWillClose (XStats pattern).
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationVisibilityChanged),
            name: NSApplication.didHideNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(applicationVisibilityChanged),
            name: NSApplication.didUnhideNotification,
            object: nil
        )
    }

    var isVisible: Bool {
        window?.isVisible == true
            && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
            && !NSApp.isHidden
    }
    var nsWindow: NSWindow? { window }

    func close() {
        window?.performClose(nil)
    }

    func show(section: MainWindowSection? = nil) {
        if let section { model.selectedSection = section }
        let window = self.window ?? makeWindow()
        self.window = window
        isOpen = true
        if !keepsAppRegular {
            keepsAppRegular = true
            WindowActivationPolicy.retain()
        }
        if NSApp.isHidden { NSApp.unhide(nil) }
        NSApp.activate()
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
        updateVisibility()
    }

    func showSaveDiscovered(discoveredId: String?, arabic: String) {
        model.pendingDiscoveryDraft = DiscoveryDraft(discoveredId: discoveredId, arabic: arabic)
        show(section: .adhkar)
    }

    @objc private func applicationVisibilityChanged(_ notification: Notification) {
        updateVisibility()
    }

    private func makeWindow() -> NSWindow {
        let host = NSHostingController(
            rootView: MainWindowView(
                controller: sessionController,
                model: model,
                onSaveDiscovered: { [weak self] discoveredId, arabic in
                    self?.showSaveDiscovered(discoveredId: discoveredId, arabic: arabic)
                }
            )
        )
        host.sizingOptions = []
        host.view.widthAnchor.constraint(greaterThanOrEqualToConstant: 840).isActive = true
        host.view.heightAnchor.constraint(greaterThanOrEqualToConstant: 540).isActive = true

        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable]
        window.title = "Dhikr"
        window.isReleasedWhenClosed = false
        window.hidesOnDeactivate = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 840, height: 540)
        window.setFrame(window.frameRect(forContentRect: initialFrame()), display: false)
        window.setFrameAutosaveName("DhikrMainWindow.v1")
        return window
    }

    private func initialFrame() -> NSRect {
        let visible = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let size = NSSize(
            width: min(980, max(760, visible.width - 96)),
            height: min(680, max(540, visible.height - 96))
        )
        return NSRect(
            x: visible.midX - size.width / 2,
            y: visible.midY - size.height / 2,
            width: size.width,
            height: size.height
        )
    }

    private func updateVisibility() {
        model.isVisible = window?.isVisible == true
            && window?.isMiniaturized == false
            && window?.occlusionState.contains(.visible) == true
            && !NSApp.isHidden
    }

    func windowWillClose(_ notification: Notification) {
        isOpen = false
        model.isVisible = false
        if keepsAppRegular {
            keepsAppRegular = false
            WindowActivationPolicy.release()
        }
    }

    func windowDidMiniaturize(_ notification: Notification) {
        model.isVisible = false
    }

    func windowDidDeminiaturize(_ notification: Notification) {
        updateVisibility()
    }

    func windowDidChangeOcclusionState(_ notification: Notification) {
        updateVisibility()
    }
}
