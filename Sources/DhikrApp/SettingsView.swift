import SwiftUI
import AppKit
import UserNotifications

/// Settings live in the unified window and cover user-shaped differences only.
/// Correctness internals (detection strictness, decode parameters) remain hardwired.
struct SettingsPageView: View {
    @ObservedObject var controller: SessionController
    @AppStorage("autoEndMinutes") private var autoEndMinutes = 0
    @AppStorage("remindersEnabled") private var remindersEnabled = true
    @AppStorage("reminderHour") private var reminderHour = 21
    @AppStorage("sessionRecordingEnabled") private var recordingEnabled = true

    private let systemInputTag = "system-default-input"

    var body: some View {
        Form {
            sessionsSection
            remindersSection
            audioSection
            privacySection
            aboutSection
        }
        .formStyle(.grouped)
        .dhikrSoftTopScrollEdge()
        .scrollContentBackground(.hidden)
        .frame(maxWidth: 760)
        .frame(maxWidth: .infinity)
    }

    private var sessionsSection: some View {
        Section {
            Picker(selection: $autoEndMinutes) {
                Text("Never").tag(0)
                Text("After 2 minutes without dhikr").tag(2)
                Text("After 5 minutes without dhikr").tag(5)
                Text("After 10 minutes without dhikr").tag(10)
            } label: {
                settingLabel(
                    "End free-form sessions",
                    subtitle: "Choose when an inactive listening session should end itself."
                )
            }
        } header: {
            Text("Sessions")
        } footer: {
            sectionFooter("Ambient sound and conversation do not count — the clock only resets when a dhikr is actually detected.")
        }
    }

    private var remindersSection: some View {
        Section {
            Toggle(isOn: $remindersEnabled) {
                settingLabel(
                    "Daily reminder",
                    subtitle: "A gentle nudge, never a streak threat."
                )
            }
            .onChange(of: remindersEnabled) {
                ReminderManager.shared.reschedule()
            }

            if remindersEnabled {
                Picker(selection: $reminderHour) {
                    ForEach([18, 19, 20, 21, 22, 23], id: \.self) { hour in
                        Text(formatHour(hour)).tag(hour)
                    }
                } label: {
                    settingLabel(
                        "Remind at",
                        subtitle: "Delivered once per day at the chosen hour."
                    )
                }
                .onChange(of: reminderHour) {
                    ReminderManager.shared.reschedule()
                }
            }
        } header: {
            Text("Reminders")
        } footer: {
            sectionFooter("One quiet notification if no adhkar were counted yet today, or if an unfinished session is waiting.")
        }
    }

    private var audioSection: some View {
        Section {
            Picker(selection: inputDeviceSelection) {
                Text("System Default").tag(systemInputTag)
                if !controller.inputUsesSystemDefault,
                   let selectedInputUID = controller.selectedInputUID,
                   !controller.inputDevices.contains(where: { $0.uid == selectedInputUID }) {
                    Text(controller.inputDeviceName).tag(selectedInputUID)
                }
                ForEach(controller.inputDevices, id: \.uid) { device in
                    Text(device.name).tag(device.uid)
                }
            } label: {
                settingLabel(
                    "Input device",
                    subtitle: controller.inputUsesSystemDefault
                        ? "Following the system input."
                        : "Pinned to this microphone."
                )
            }
        } header: {
            Text("Audio input")
        } footer: {
            sectionFooter("Dhikr follows the system input unless you pin a specific microphone. Device switching is handled by the CoreAudio pipeline already used for capture.")
        }
    }

    private var privacySection: some View {
        Section {
            Toggle(isOn: $recordingEnabled) {
                settingLabel(
                    "Record sessions for debugging",
                    subtitle: "Useful while recognition is being tuned; turn off for the strictest local footprint."
                )
            }
        } header: {
            Text("Privacy")
        } footer: {
            sectionFooter("Recording stores audio and event logs locally in ~/Library/Application Support/Dhikr/recordings. Nothing leaves the device.")
        }
    }

    private var aboutSection: some View {
        Section {
            LabeledContent {
                Text(UpdateService.shared.versionLine)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            } label: {
                settingLabel(
                    "Dhikr",
                    subtitle: "On-device voice dhikr counter. No accounts, no analytics — audio never leaves the device."
                )
            }

            Toggle(isOn: automaticUpdateChecks) {
                settingLabel(
                    "Check for updates automatically",
                    subtitle: "Updates download in the background and install themselves in place."
                )
            }

            Button {
                UpdateService.shared.checkForUpdates()
            } label: {
                Text("Check for Updates…")
            }
        } header: {
            Text("About")
        } footer: {
            sectionFooter("In-place updates never repeat the one-time right-click install or the microphone permission. The number in parentheses is the build version updates are compared by.")
        }
    }

    private var automaticUpdateChecks: Binding<Bool> {
        Binding(
            get: { UpdateService.shared.automaticallyChecksForUpdates },
            set: { UpdateService.shared.automaticallyChecksForUpdates = $0 }
        )
    }

    private var inputDeviceSelection: Binding<String> {
        Binding(
            get: {
                controller.inputUsesSystemDefault
                    ? systemInputTag
                    : (controller.selectedInputUID ?? systemInputTag)
            },
            set: { selection in
                controller.selectInputDevice(uid: selection == systemInputTag ? nil : selection)
            }
        )
    }

    private func settingLabel(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
            Text(subtitle)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sectionFooter(_ text: String) -> some View {
        Text(text)
            .font(.footnote)
            .foregroundStyle(.secondary)
            .multilineTextAlignment(.leading)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func formatHour(_ hour: Int) -> String {
        let h = hour % 12 == 0 ? 12 : hour % 12
        return "\(h):00 \(hour < 12 ? "AM" : "PM")"
    }
}
