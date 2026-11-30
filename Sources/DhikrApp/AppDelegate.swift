import AppKit
import SwiftUI
import DhikrCore
import DhikrAppleML
import Sparkle

@MainActor final class AppDelegate: NSObject, NSApplicationDelegate {
    private var statusItem: NSStatusItem!
    private let ambient = AmbientPanel()
    let controller = SessionController()
    private var mainWindow: MainWindowController!
    /// Sparkle in-place self-updates: critical for unsigned distribution, where
    /// every manual DMG re-download would repeat the Gatekeeper right-click dance
    /// and re-prompt mic permission. In-place updates inherit neither.
    /// Owned by UpdateService so Settings → About drives the same instance.
    private var updaterController: SPUStandardUpdaterController { UpdateService.shared.controller }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Eagerly start the updater: the computed property above is lazy, but
        // automatic background checks must begin at launch, not on first menu use.
        _ = updaterController
        terminateSiblingInstances()
        mainWindow = MainWindowController(sessionController: controller)
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = statusItem.button {
            button.title = "ٱللَّٰه"
            button.font = NSFont(name: "GeezaPro", size: 15) ?? .menuBarFont(ofSize: 0)
            button.action = #selector(statusItemClicked)
            button.target = self
            // left click toggles the ambient panel; right click shows the app menu
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        controller.onCountChange = { [weak self] count in
            // the menu bar itself is the ambient display: live count during sessions
            self?.statusItem.button?.title = count > 0 ? "ٱللَّٰه \(count)" : "ٱللَّٰه"
        }
        ambient.onSpace = { [controller] in controller.tap() }
        ambient.shouldHandleSpace = { [controller] in
            controller.engine != nil || controller.freeform != nil
        }
        controller.onSessionStarted = { [weak self] in
            // voice sessions only: tap-mode users need the panel open to tap.
            // give the session view a beat to materialize, then fade away —
            // from here the menu bar count is the ambient display
            guard let self, self.controller.voiceAvailable else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.ambient.close()
            }
        }
        controller.onMilestone = { Feedback.milestone() }
        controller.onTargetReached = { Feedback.targetReached() }
        ReminderManager.shared.requestAuthorization()
        ReminderManager.shared.reschedule()
        attachVoiceIfPossible()
    }

    /// Voice recognition: load the CoreML transcriber (~150ms, 131MB models) on a
    /// background thread, then wire the recognition pipeline into the controller.
    private func attachVoiceIfPossible() {
        Task.detached(priority: .userInitiated) { [controller] in
            do {
                let transcriber = try NawahCoreMLTranscriber.bundled()
                let vad: VADScoring
                let agcEnabled: Bool
                do {
                    vad = try SileroVAD.bundled()
                    agcEnabled = true
                } catch {
                    NSLog("Silero VAD unavailable: \(error) — falling back to energy VAD")
                    vad = EnergyVAD()
                    // AGC raises the measured noise floor into the energy VAD's
                    // trigger range; the fallback keeps the proven raw pipeline.
                    agcEnabled = false
                }
                let acousticScorer: NawahAcousticScorer?
                do {
                    acousticScorer = try NawahAcousticScorer.bundled()
                } catch {
                    NSLog("Acoustic tie-breaker unavailable: \(error) — running text-only free-form detection")
                    acousticScorer = nil
                }
                let recognizer = NawahRecognizer(vad: vad, transcriber: transcriber, agcEnabled: agcEnabled)
                await MainActor.run {
                    controller.attachRecognizer(recognizer, acousticScorer: acousticScorer)
                }
            } catch {
                NSLog("Voice recognition unavailable: \(error) — tap mode still works")
            }
        }
    }

    @objc private func statusItemClicked() {
        if NSApp.currentEvent?.type == .rightMouseUp {
            showMenu()
        } else {
            ambient.toggle(below: statusItem) { anchorScreen in
                SessionPanelView(controller: controller, anchorScreen: anchorScreen)
            }
        }
    }

    private func showMenu() {
        let menu = NSMenu()
        addMenuItem(menu, title: "Open Dhikr", action: #selector(openMainWindowMenu))
        menu.addItem(.separator())
        addMenuItem(menu, title: "History", action: #selector(openHistoryMenu))
        addMenuItem(menu, title: "Routines", action: #selector(openRoutinesMenu))
        addMenuItem(menu, title: "Adhkar", action: #selector(openAdhkarMenu))
        addMenuItem(menu, title: "Settings…", action: #selector(showSettings))
        let updateItem = NSMenuItem(
            title: "Check for Updates…",
            action: #selector(SPUStandardUpdaterController.checkForUpdates(_:)),
            keyEquivalent: ""
        )
        updateItem.target = updaterController
        menu.addItem(updateItem)
        menu.addItem(.separator())
        addMenuItem(menu, title: "Quit Dhikr", action: #selector(quit), keyEquivalent: "q")
        // popUp anchored inside the button — reliable unlike the menu/performClick/nil dance
        if let button = statusItem.button {
            menu.popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.height + 6), in: button)
        }
    }

    private func addMenuItem(_ menu: NSMenu, title: String, action: Selector, keyEquivalent: String = "") {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        menu.addItem(item)
    }

    @objc private func openMainWindowMenu() { openMainWindow() }
    @objc private func openHistoryMenu() { openMainWindow(section: .history) }
    @objc private func openRoutinesMenu() { openMainWindow(section: .routines) }
    @objc private func openAdhkarMenu() { openMainWindow(section: .adhkar) }

    func openMainWindow(section: MainWindowSection? = nil) {
        ambient.close()
        mainWindow.show(section: section)
    }

    func showSaveDiscovered(discoveredId: String?, arabic: String) {
        ambient.close()
        mainWindow.showSaveDiscovered(discoveredId: discoveredId, arabic: arabic)
    }

    func closePopover() {
        ambient.close()
    }

    /// catch-all: ANY graceful termination path (AppleEvent quit, system shutdown,
    /// activity monitor Quit) removes the icon here — quitGracefully is not the
    /// only way the app can exit
    func applicationWillTerminate(_ notification: Notification) {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
        }
    }

    @objc private func quit() {
        quitGracefully()
    }

    @objc func showSettings() {
        openMainWindow(section: .settings)
    }

    /// Deterministic quit, orchestrated here because the status item lives here.
    /// 1. remove the menu bar icon FIRST — instant feedback, and no ghost icon:
    ///    macOS frequently fails to clean up status items when a process dies,
    ///    so we never rely on death-cleanup
    /// 2. stop capture off the terminate path so AVFoundation teardown can't
    ///    deadlock AppKit termination
    /// 3. graceful terminate + hard exit fallback — death within ~2s regardless
    @objc func quitGracefully() {
        if let statusItem {
            NSStatusBar.system.removeStatusItem(statusItem)
            self.statusItem = nil
        }
        controller.shutdownAudio()
        NSApp.terminate(nil)
        DispatchQueue.global().asyncAfter(deadline: .now() + 2.0) {
            exit(0)
        }
    }

    /// Exactly one instance may live. A leftover instance is worse than useless:
    /// LaunchServices dedupes `open` by bundle id, so a zombie makes the app
    /// "refuse to start" — every new launch no-ops into the dead one. The fresh
    /// instance therefore retires any others at launch, gracefully then forcibly.
    private func terminateSiblingInstances() {
        guard let bundleID = Bundle.main.bundleIdentifier else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        let siblings = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.processIdentifier != me }
        for sibling in siblings {
            NSLog("retiring older Dhikr instance pid \(sibling.processIdentifier)")
            sibling.terminate()
        }
        guard !siblings.isEmpty else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) {
            for app in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                where app.processIdentifier != me {
                app.forceTerminate()
            }
        }
    }
}
