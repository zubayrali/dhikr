import SwiftUI
import DhikrCore

/// Inline creation/editing forms for the user library — they live inside the
/// picker's scroll view rather than separate windows, keeping session setup in
/// one surface. Create and edit share each form so editing is nearly free.

/// Create or edit a custom dhikr phrase. Detection picks it up automatically
/// at the next session start — the extractor is built from the merged library.
struct CustomDhikrForm: View {
    @ObservedObject var controller: SessionController
    /// non-nil when editing an existing entry
    let editing: Dhikr?
    let onClose: () -> Void

    @State private var arabic: String
    @State private var transliteration: String
    @State private var target: Int

    init(controller: SessionController, editing: Dhikr? = nil, onClose: @escaping () -> Void) {
        self.controller = controller
        self.editing = editing
        self.onClose = onClose
        _arabic = State(initialValue: editing?.arabic ?? "")
        _transliteration = State(initialValue: editing?.transliteration ?? "")
        _target = State(initialValue: editing?.defaultTarget ?? 100)
    }

    private var compactLen: Int {
        ArabicNormalize.compact(arabic).count
    }

    /// the library entry this phrase collides with, if any — matching is blind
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
        VStack(alignment: .leading, spacing: 8) {
            Text(editing == nil ? "New dhikr" : "Edit dhikr")
                .font(.system(size: 11, weight: .semibold))

            TextField("العربية — the phrase as you recite it", text: $arabic)
                .textFieldStyle(.roundedBorder)
                .font(.custom("GeezaPro", size: 14))
                .environment(\.layoutDirection, .rightToLeft)
                .controlSize(.small)

            TextField("Transliteration (optional)", text: $transliteration)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .controlSize(.small)

            Stepper("Target: \(target)", value: $target, in: 1...1000)
                .font(.system(size: 11))

            if let clash = collision {
                Text("Already understood — this is a form of \"\(clash.transliteration.isEmpty ? clash.id : clash.transliteration)\". Free listening counts it there.")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if valid && compactLen < 7 {
                Text("Very short phrases can't be detected in free listening — guided counting still works.")
                    .font(.system(size: 9))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else if valid {
                Text("Free listening will understand this phrase automatically.")
                    .font(.system(size: 9))
                    .foregroundStyle(.secondary)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .controlSize(.small)
                Button(editing == nil ? "Add" : "Save") {
                    controller.saveCustomDhikr(
                        id: editing?.id,
                        arabic: arabic,
                        transliteration: transliteration,
                        target: target)
                    onClose()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(!valid)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
    }
}

/// Compose or edit a routine — an ordered sequence of (dhikr, target) steps.
/// A one-step routine is a target override; multi-step is a true composition
/// like tasbih-after-prayer.
struct RoutineComposer: View {
    @ObservedObject var controller: SessionController
    let editing: DhikrSet?
    let onClose: () -> Void

    struct DraftStep: Identifiable, Equatable {
        let id = UUID()
        var dhikrId: String
        var target: Int
    }

    @State private var name: String
    @State private var steps: [DraftStep]

    init(controller: SessionController, editing: DhikrSet? = nil, onClose: @escaping () -> Void) {
        self.controller = controller
        self.editing = editing
        self.onClose = onClose
        _name = State(initialValue: editing?.name ?? "")
        if let editing {
            _steps = State(initialValue: editing.steps.map { DraftStep(dhikrId: $0.dhikrId, target: $0.target) })
        } else {
            _steps = State(initialValue: [DraftStep(dhikrId: DhikrLibrary.adhkar.first?.id ?? "istighfar", target: 100)])
        }
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !steps.isEmpty
            && steps.allSatisfy { $0.target > 0 }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(editing == nil ? "New routine" : "Edit routine")
                .font(.system(size: 11, weight: .semibold))

            TextField("Name — e.g. Morning wird", text: $name)
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 11))
                .controlSize(.small)

            ForEach($steps) { $step in
                HStack(spacing: 6) {
                    Menu {
                        ForEach(DhikrLibrary.adhkar) { dhikr in
                            Button(action: { step.dhikrId = dhikr.id }) {
                                HStack {
                                    Text(dhikr.transliteration.isEmpty ? dhikr.id : dhikr.transliteration)
                                    if step.dhikrId == dhikr.id {
                                        Image(systemName: "checkmark")
                                    }
                                }
                            }
                        }
                    } label: {
                        Text(DhikrLibrary.dhikr(step.dhikrId)?.transliteration ?? step.dhikrId)
                            .font(.system(size: 10))
                            .lineLimit(1)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 5))

                    Stepper("\(step.target)", value: $step.target, in: 1...1000)
                        .font(.system(size: 10))
                        .fixedSize()

                    Button(action: { steps.removeAll { $0.id == step.id } }) {
                        Image(systemName: "minus.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .disabled(steps.count <= 1)
                }
            }

            Button(action: {
                steps.append(DraftStep(dhikrId: DhikrLibrary.adhkar.first?.id ?? "istighfar", target: 100))
            }) {
                Label("Add step", systemImage: "plus")
                    .font(.system(size: 10, weight: .medium))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.tint)

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .controlSize(.small)
                Button(editing == nil ? "Create" : "Save") {
                    controller.saveCustomSet(
                        id: editing?.id,
                        name: name,
                        steps: steps.map { SetStep(dhikrId: $0.dhikrId, target: $0.target) })
                    onClose()
                }
                .controlSize(.small)
                .buttonStyle(.borderedProminent)
                .disabled(!valid)
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 9))
    }
}
