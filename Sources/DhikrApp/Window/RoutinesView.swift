import SwiftUI
import DhikrCore

/// Full-width routine management. Built-in compositions are fixed reference
/// points; only user-created `custom-set-*` routines can be edited or deleted.
struct RoutinesView: View {
    @ObservedObject var controller: SessionController
    @State private var selectedSetID: String?
    @State private var editorMode: EditorMode?

    private enum EditorMode: Equatable {
        case create
        case edit(String)
    }

    var body: some View {
        let _ = controller.userLibraryVersion
        let routines = DhikrLibrary.sets
        let selected = effectiveSelection(in: routines)

        HStack(alignment: .top, spacing: DS.Spacing.lg) {
            routineList(routines: routines, selected: selected)
                .frame(width: 284)
            detailColumn(for: selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(DS.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func effectiveSelection(in routines: [DhikrSet]) -> DhikrSet? {
        if let selectedSetID, let match = routines.first(where: { $0.id == selectedSetID }) {
            return match
        }
        return routines.first
    }

    private func routineList(routines: [DhikrSet], selected: DhikrSet?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                CardHeader("Routines", subtitle: "Guided sequences") {
                    Button {
                        editorMode = .create
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Compose a routine")
                }

                ScrollView {
                    VStack(spacing: DS.Spacing.xxs) {
                        ForEach(routines) { set in
                            RoutineListRow(
                                set: set,
                                isSelected: selected?.id == set.id,
                                action: {
                                    selectedSetID = set.id
                                    editorMode = nil
                                },
                                onEdit: { editorMode = .edit(set.id) },
                                onDelete: {
                                    controller.deleteCustomSet(id: set.id)
                                    if selectedSetID == set.id { selectedSetID = nil }
                                    editorMode = nil
                                }
                            )
                        }
                    }
                    .padding(.vertical, DS.Spacing.xxs)
                }
                .frame(maxHeight: .infinity)
                .scrollBounceBehavior(.basedOnSize)
                .dhikrSoftTopScrollEdge()
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func detailColumn(for selected: DhikrSet?) -> some View {
        ScrollView {
            detail(for: selected)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .dhikrSoftTopScrollEdge()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func detail(for selected: DhikrSet?) -> some View {
        switch editorMode {
        case .create:
            RoutineEditor(controller: controller, editing: nil) { savedID in
                if let savedID { selectedSetID = savedID }
                editorMode = nil
            }
        case .edit(let id):
            if let set = DhikrLibrary.sets.first(where: { $0.id == id }), id.hasPrefix("custom-set-") {
                RoutineEditor(controller: controller, editing: set) { savedID in
                    if let savedID { selectedSetID = savedID }
                    editorMode = nil
                }
            } else {
                editorMissing
            }
        case nil:
            if let selected {
                RoutineDetail(controller: controller, routine: selected) {
                    editorMode = .edit(selected.id)
                } onDelete: {
                    controller.deleteCustomSet(id: selected.id)
                    selectedSetID = nil
                    editorMode = nil
                }
            } else {
                editorMissing
            }
        }
    }

    private var editorMissing: some View {
        Card {
            Text("Choose a routine, or compose a new one.")
                .font(DS.Typography.callout)
                .foregroundStyle(DS.Colors.secondaryText)
        }
    }
}

private struct RoutineListRow: View {
    let set: DhikrSet
    let isSelected: Bool
    let action: () -> Void
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false

    private var rowFill: Color {
        if isSelected { return DS.Colors.accentSurface }
        return hovering ? Color.primary.opacity(0.055) : Color.clear
    }

    var body: some View {
        Button(action: action) {
            HStack(spacing: DS.Spacing.sm) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(set.name)
                        .font(DS.Typography.bodyEmphasis)
                        .foregroundStyle(DS.Colors.primaryText)
                        .lineLimit(1)
                    Text("\(set.steps.count) steps · \(set.steps.map(\.target).reduce(0, +)) total")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                Spacer()
                if set.id.hasPrefix("custom-set-") {
                    Text("Custom")
                        .font(DS.Typography.captionEmphasis)
                        .foregroundStyle(DS.Colors.accent)
                }
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, DS.Spacing.xs)
            .background(rowFill, in: RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if set.id.hasPrefix("custom-set-") {
                Button("Edit", action: onEdit)
                Button("Delete", role: .destructive, action: onDelete)
            }
        }
    }
}

private struct RoutineDetail: View {
    @ObservedObject var controller: SessionController
    let routine: DhikrSet
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var isCustom: Bool { routine.id.hasPrefix("custom-set-") }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                CardHeader(
                    routine.name,
                    subtitle: isCustom ? "Custom routine" : "Built-in routine · fixed"
                ) {
                    if isCustom {
                        HStack(spacing: DS.Spacing.sm) {
                            Button("Edit", action: onEdit)
                                .controlSize(.small)
                            Button("Delete", role: .destructive, action: onDelete)
                                .controlSize(.small)
                        }
                    }
                }

                VStack(spacing: DS.Spacing.sm) {
                    ForEach(Array(routine.steps.enumerated()), id: \.offset) { index, step in
                        HStack(spacing: DS.Spacing.md) {
                            Text("\(index + 1)")
                                .font(DS.Typography.captionEmphasis)
                                .foregroundStyle(DS.Colors.secondaryText)
                                .frame(width: 22, height: 22)
                                .background(Color.primary.opacity(0.07), in: Circle())
                            if let dhikr = DhikrLibrary.dhikr(step.dhikrId) {
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(dhikr.arabic)
                                        .font(DS.Typography.arabicBody)
                                        .environment(\.layoutDirection, .rightToLeft)
                                    Text(dhikr.transliteration)
                                        .font(DS.Typography.footnote)
                                        .foregroundStyle(DS.Colors.secondaryText)
                                }
                            } else {
                                Text(step.dhikrId)
                                    .font(DS.Typography.bodyEmphasis)
                            }
                            Spacer()
                            Text("×\(step.target)")
                                .font(DS.Typography.bodyEmphasis)
                                .foregroundStyle(DS.Colors.primaryText)
                                .monospacedDigit()
                        }
                        .padding(.vertical, DS.Spacing.xs)
                        if index < routine.steps.count - 1 { HairlineDivider() }
                    }
                }
            }
        }
    }
}

private struct RoutineEditor: View {
    struct DraftStep: Identifiable, Equatable {
        let id = UUID()
        var dhikrId: String
        var target: Int
    }

    @ObservedObject var controller: SessionController
    let editing: DhikrSet?
    let onClose: (String?) -> Void

    @State private var name: String
    @State private var steps: [DraftStep]

    init(controller: SessionController, editing: DhikrSet?, onClose: @escaping (String?) -> Void) {
        self.controller = controller
        self.editing = editing
        self.onClose = onClose
        _name = State(initialValue: editing?.name ?? "")
        _steps = State(initialValue: editing?.steps.map {
            DraftStep(dhikrId: $0.dhikrId, target: $0.target)
        } ?? [DraftStep(dhikrId: DhikrLibrary.adhkar.first?.id ?? "istighfar", target: 100)])
    }

    private var valid: Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !steps.isEmpty
            && steps.allSatisfy { $0.target > 0 }
    }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                CardHeader(
                    editing == nil ? "New routine" : "Edit routine",
                    subtitle: "Steps play in order; the composer uses the full window width"
                )

                VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                    Text("Name")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                    TextField("Morning wird", text: $name)
                        .textFieldStyle(.roundedBorder)
                        .font(DS.Typography.body)
                }

                VStack(alignment: .leading, spacing: DS.Spacing.sm) {
                    Text("Steps")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                    ForEach($steps) { $step in
                        HStack(spacing: DS.Spacing.md) {
                            dhikrPicker(for: $step)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            Stepper("×\(step.target)", value: $step.target, in: 1...1000)
                                .font(DS.Typography.body)
                                .frame(width: 150)
                            Button {
                                steps.removeAll { $0.id == step.id }
                            } label: {
                                Image(systemName: "minus.circle")
                            }
                            .buttonStyle(.borderless)
                            .foregroundStyle(DS.Colors.secondaryText)
                            .disabled(steps.count <= 1)
                        }
                    }
                    Button {
                        steps.append(DraftStep(dhikrId: DhikrLibrary.adhkar.first?.id ?? "istighfar", target: 100))
                    } label: {
                        Label("Add step", systemImage: "plus")
                    }
                    .buttonStyle(.borderless)
                }

                HStack {
                    Spacer()
                    Button("Cancel") { onClose(nil) }
                        .controlSize(.regular)
                    Button(editing == nil ? "Create routine" : "Save routine") {
                        let id = controller.saveCustomSet(
                            id: editing?.id,
                            name: name,
                            steps: steps.map { SetStep(dhikrId: $0.dhikrId, target: $0.target) }
                        )
                        onClose(id)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(!valid)
                }
            }
        }
    }

    private func dhikrPicker(for step: Binding<DraftStep>) -> some View {
        Picker(selection: step.dhikrId) {
            ForEach(DhikrLibrary.adhkar) { dhikr in
                Text(dhikr.transliteration.isEmpty ? dhikr.arabic : dhikr.transliteration)
                    .tag(dhikr.id)
            }
        } label: {
            Text("Dhikr")
        }
        .pickerStyle(.menu)
        .labelsHidden()
    }
}
