import SwiftUI
import AppKit
import UserNotifications

/// Settings window — the home for genuinely user-shaped differences, never for
/// correctness internals (detection strictness, decode parameters stay hardwired:
/// exposing them would let users break the accuracy contract undetectably).
///
/// Design rule: every entry ships with the right answer for most people.
struct SettingsView: View {
    /// minutes without detected dhikr before a free-form session ends itself; 0 = never
    @AppStorage("autoEndMinutes") private var autoEndMinutes = 0
    @AppStorage("remindersEnabled") private var remindersEnabled = true
    @AppStorage("reminderHour") private var reminderHour = 21
    @AppStorage("sessionRecordingEnabled") private var recordingEnabled = true

    var body: some View {
        Form {
            Section {
                Picker("End free-form sessions after", selection: $autoEndMinutes) {
                    Text("Never — I end them myself").tag(0)
                    Text("2 minutes without dhikr").tag(2)
                    Text("5 minutes without dhikr").tag(5)
                    Text("10 minutes without dhikr").tag(10)
                }
                .pickerStyle(.menu)
                Text("Ambient sound and conversation do not count — the clock only resets when a dhikr is actually detected.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Sessions")
                    .font(.system(size: 11, weight: .semibold))
            }

            Section {
                Toggle("Daily reminder", isOn: $remindersEnabled)
                if remindersEnabled {
                    Picker("Remind at", selection: $reminderHour) {
                        ForEach([18, 19, 20, 21, 22, 23], id: \.self) { hour in
                            Text(formatHour(hour)).tag(hour)
                        }
                    }
                    .pickerStyle(.menu)
                    .onChange(of: reminderHour) { _ in
                        ReminderManager.shared.reschedule()
                    }
                }
                Text("One quiet notification if no adhkar were counted yet today.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
            } header: {
                Text("Reminders")
                    .font(.system(size: 11, weight: .semibold))
            }

            Section {
                Toggle("Record sessions for debugging", isOn: $recordingEnabled)
                Text("Stores audio + event logs locally in ~/Library/Application Support/Dhikr/recordings. Never leaves the device. Off is the right choice once anyone else installs this app.")
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } header: {
                Text("Privacy")
                    .font(.system(size: 11, weight: .semibold))
            }
        }
        .formStyle(.grouped)
        .frame(width: 420)
        .fixedSize(horizontal: false, vertical: true)
        .padding()
    }

    private func formatHour(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        return "\(h):00 \(hour < 12 ? "AM" : "PM")"
    }
}

/// The settings window for a pure-AppKit accessory app: no SwiftUI Settings
/// scene exists without the app lifecycle, so we host the view manually.
@MainActor
final class SettingsWindowController {
    static let shared = SettingsWindowController()
    private var window: NSWindow?

    func show() {
        if let window {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let hosting = NSHostingController(rootView: SettingsView())
        let window = NSWindow(contentViewController: hosting)
        window.title = "Dhikr Settings"
        window.styleMask = [.titled, .closable]
        window.center()
        window.isReleasedWhenClosed = false
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        self.window = window
    }
}
