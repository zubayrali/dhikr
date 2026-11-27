import SwiftUI
import DhikrCore

/// Create or edit a custom dhikr phrase in the Main Window. Detection picks it
/// up automatically at the next session start — the extractor is built from the
/// merged library. The collision guard is part of the detection contract: the
/// same audible form must never be claimable by two ids.
struct CustomDhikrForm: View {
    @ObservedObject var controller: SessionController
    /// non-nil when editing an existing entry
    let editing: Dhikr?
    let discoveryDraft: DiscoveryDraft?
    /// Receives the saved id, or nil when cancelled.
    let onClose: (String?) -> Void

    @State private var arabic: String
    @State private var transliteration: String
    @State private var target: Int

    init(controller: SessionController, editing: Dhikr? = nil, discoveryDraft: DiscoveryDraft? = nil, onClose: @escaping (String?) -> Void) {
        self.controller = controller
        self.editing = editing
        self.discoveryDraft = discoveryDraft
        self.onClose = onClose
        _arabic = State(initialValue: editing?.arabic ?? discoveryDraft?.arabic ?? "")
        _transliteration = State(initialValue: editing?.transliteration ?? "")
        _target = State(initialValue: editing?.defaultTarget ?? 100)
    }

    private var compactLen: Int {
        ArabicNormalize.compact(arabic).count
    }

    /// The library entry this phrase collides with, if any — matching is blind
    /// to entry boundaries, so a duplicate means the same audio counts under two
    /// ids unpredictably. Editing excludes self.
    private var collision: Dhikr? {
        let form = ArabicNormalize.compact(arabic)
        guard form.count >= 4 else { return nil }
        for entry in DhikrLibrary.adhkar where entry.id != editing?.id {
            let forms = [entry.arabic] + entry.variants
            if forms.contains(where: { ArabicNormalize.compact($0) == form }) {
                return entry
            }
        }
        return nil
    }

    private var valid: Bool {
        !arabic.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && target > 0 && collision == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.lg) {
            CardHeader(
                editing == nil ? "New dhikr" : "Edit dhikr",
                subtitle: "Custom entries join free listening exactly like the built-in library"
            )

            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Arabic")
                    .font(DS.Typography.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                TextField("العربية — the phrase as you recite it", text: $arabic)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.arabicBody)
                    .environment(\.layoutDirection, .rightToLeft)
            }

            VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                Text("Transliteration")
                    .font(DS.Typography.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
                TextField("Optional — e.g. subhanAllah", text: $transliteration)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Typography.body)
            }

            Stepper("Default target: \(target)", value: $target, in: 1...1000)
                .font(DS.Typography.body)

            if let clash = collision {
                Label(
                    "Already understood — this is a form of \"\(clash.transliteration.isEmpty ? clash.id : clash.transliteration)\". Free listening counts it there.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.warning)
                .fixedSize(horizontal: false, vertical: true)
            } else if valid && compactLen < 7 {
                Label(
                    "Very short phrases can't be detected in free listening — guided counting still works.",
                    systemImage: "exclamationmark.triangle"
                )
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.warning)
                .fixedSize(horizontal: false, vertical: true)
            } else if valid {
                Text("Free listening will understand this phrase automatically.")
                    .font(DS.Typography.footnote)
                    .foregroundStyle(DS.Colors.secondaryText)
            }

            HStack {
                Spacer()
                Button("Cancel") { onClose(nil) }
                Button(editing == nil ? "Add dhikr" : "Save dhikr") {
                    let id: String
                    if let discoveredId = discoveryDraft?.discoveredId {
                        id = controller.saveDiscoveredDhikr(
                            discoveredId: discoveredId,
                            arabic: arabic,
                            transliteration: transliteration,
                            target: target)
                    } else {
                        id = controller.saveCustomDhikr(
                            id: editing?.id,
                            arabic: arabic,
                            transliteration: transliteration,
                            target: target,
                            origin: discoveryDraft == nil ? nil : .discovered)
                    }
                    onClose(id)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!valid)
            }
        }
    }
}
