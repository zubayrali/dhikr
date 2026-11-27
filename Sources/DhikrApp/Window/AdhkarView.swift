import SwiftUI
import DhikrCore

/// Searchable detection library. Builtins are immutable reference entries;
/// custom adhkar use the same collision-guarded editor everywhere.
struct AdhkarView: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var model: MainWindowModel
    @State private var search = ""
    @State private var selectedDhikrID: String?
    @State private var editorMode: EditorMode?
    @State private var discoveryDraftRevision = 0
    @State private var presentedDiscoveryDraft: DiscoveryDraft?

    private enum EditorMode: Equatable {
        case create
        case edit(String)
    }

    private var filteredAdhkar: [Dhikr] {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let all = DhikrLibrary.adhkar
        guard !query.isEmpty else { return all }
        return all.filter { dhikr in
            dhikr.arabic.localizedCaseInsensitiveContains(query)
                || dhikr.transliteration.localizedCaseInsensitiveContains(query)
                || dhikr.variants.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    var body: some View {
        let _ = controller.userLibraryVersion
        let adhkar = filteredAdhkar
        let selected = effectiveSelection(in: adhkar)

        HStack(alignment: .top, spacing: DS.Spacing.lg) {
            browser(adhkar: adhkar, selected: selected)
                .frame(width: 318)
            detailColumn(for: selected)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .padding(DS.Spacing.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear(perform: presentPendingDiscoveryDraft)
        .onChange(of: model.pendingDiscoveryDraft) { _, _ in
            presentPendingDiscoveryDraft()
        }
    }

    private func presentPendingDiscoveryDraft() {
        guard let draft = model.pendingDiscoveryDraft else {
            presentedDiscoveryDraft = nil
            return
        }
        guard draft != presentedDiscoveryDraft else { return }
        presentedDiscoveryDraft = draft
        discoveryDraftRevision += 1
        editorMode = .create
    }

    private func effectiveSelection(in adhkar: [Dhikr]) -> Dhikr? {
        if let selectedDhikrID, let match = adhkar.first(where: { $0.id == selectedDhikrID }) {
            return match
        }
        return adhkar.first
    }

    private func browser(adhkar: [Dhikr], selected: Dhikr?) -> some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                CardHeader("Library", subtitle: "\(adhkar.count) phrases") {
                    Button {
                        editorMode = .create
                    } label: {
                        Image(systemName: "plus")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .help("Add your own dhikr")
                }

                TextField("Search Arabic or transliteration", text: $search)
                    .textFieldStyle(.roundedBorder)

                if adhkar.isEmpty {
                    Spacer(minLength: 0)
                    Text("No phrases match this search.")
                        .font(DS.Typography.callout)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, DS.Spacing.lg)
                    Spacer(minLength: 0)
                } else {
                    ScrollView {
                        VStack(spacing: DS.Spacing.xxs) {
                            ForEach(adhkar) { dhikr in
                                AdhkarLibraryRow(
                                    dhikr: dhikr,
                                    isSelected: selected?.id == dhikr.id,
                                    action: {
                                        selectedDhikrID = dhikr.id
                                        editorMode = nil
                                    },
                                    onEdit: { editorMode = .edit(dhikr.id) },
                                    onDelete: {
                                        controller.deleteCustomDhikr(id: dhikr.id)
                                        if selectedDhikrID == dhikr.id { selectedDhikrID = nil }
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
            }
            .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func detailColumn(for selected: Dhikr?) -> some View {
        ScrollView {
            detail(for: selected)
                .frame(maxWidth: .infinity, alignment: .topLeading)
        }
        .scrollBounceBehavior(.basedOnSize)
        .dhikrSoftTopScrollEdge()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

    @ViewBuilder
    private func detail(for selected: Dhikr?) -> some View {
        switch editorMode {
        case .create:
            editorCard(editing: nil)
        case .edit(let id):
            if let dhikr = DhikrLibrary.adhkar.first(where: { $0.id == id }), id.hasPrefix("custom-") {
                editorCard(editing: dhikr)
            } else {
                missingEditor
            }
        case nil:
            if let selected {
                DhikrDetail(
                    dhikr: selected,
                    onEdit: { editorMode = .edit(selected.id) },
                    onDelete: {
                        controller.deleteCustomDhikr(id: selected.id)
                        selectedDhikrID = nil
                        editorMode = nil
                    }
                )
            } else {
                missingEditor
            }
        }
    }

    private func editorCard(editing: Dhikr?) -> some View {
        Card {
            CustomDhikrForm(
                controller: controller,
                editing: editing,
                discoveryDraft: editing == nil ? model.pendingDiscoveryDraft : nil
            ) { savedID in
                if let savedID { selectedDhikrID = savedID }
                model.pendingDiscoveryDraft = nil
                editorMode = nil
            }
            .id(editorFormIdentity(editing: editing))
            .padding(DS.Spacing.xs)
        }
    }

    private func editorFormIdentity(editing: Dhikr?) -> String {
        if let editing { return "edit-\(editing.id)" }
        if model.pendingDiscoveryDraft != nil { return "discovery-\(discoveryDraftRevision)" }
        return "create"
    }

    private var missingEditor: some View {
        Card {
            Text("Choose a phrase, or add your own.")
                .font(DS.Typography.callout)
                .foregroundStyle(DS.Colors.secondaryText)
        }
    }
}

private struct AdhkarLibraryRow: View {
    let dhikr: Dhikr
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
                    Text(dhikr.arabic)
                        .font(DS.Typography.arabicCaption)
                        .foregroundStyle(DS.Colors.primaryText)
                        .lineLimit(1)
                        .environment(\.layoutDirection, .rightToLeft)
                    Text(dhikr.transliteration)
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .lineLimit(1)
                    if !dhikr.variants.isEmpty {
                        Text("also: " + dhikr.variants.joined(separator: " · "))
                            .font(.custom("GeezaPro", size: 10))
                            .foregroundStyle(DS.Colors.tertiaryText)
                            .lineLimit(1)
                            .environment(\.layoutDirection, .rightToLeft)
                    }
                }
                Spacer()
                Text("×\(dhikr.defaultTarget)")
                    .font(DS.Typography.captionEmphasis)
                    .foregroundStyle(DS.Colors.tertiaryText)
                    .monospacedDigit()
            }
            .padding(.horizontal, DS.Spacing.sm)
            .padding(.vertical, DS.Spacing.xs)
            .background(rowFill, in: RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu {
            if dhikr.id.hasPrefix("custom-") {
                Button("Edit", action: onEdit)
                Button("Delete", role: .destructive, action: onDelete)
            }
        }
    }
}

private struct DhikrDetail: View {
    let dhikr: Dhikr
    let onEdit: () -> Void
    let onDelete: () -> Void

    private var isCustom: Bool { dhikr.id.hasPrefix("custom-") }

    var body: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                        Text(dhikr.arabic)
                            .font(DS.Typography.arabicDisplay)
                            .environment(\.layoutDirection, .rightToLeft)
                        Text(dhikr.transliteration)
                            .font(DS.Typography.callout)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    Spacer()
                    if isCustom {
                        HStack(spacing: DS.Spacing.sm) {
                            Button("Edit", action: onEdit)
                                .controlSize(.small)
                            Button("Delete", role: .destructive, action: onDelete)
                                .controlSize(.small)
                        }
                    }
                }

                HStack(spacing: DS.Spacing.md) {
                    detailFact("×\(dhikr.defaultTarget)", label: "default target")
                    detailFact(isCustom ? "Custom" : "Built-in", label: isCustom ? "editable" : "fixed")
                }

                if !dhikr.variants.isEmpty {
                    VStack(alignment: .leading, spacing: DS.Spacing.xs) {
                        Text("Also understood")
                            .font(DS.Typography.headline)
                            .foregroundStyle(DS.Colors.primaryText)
                        ForEach(dhikr.variants, id: \.self) { variant in
                            Text(variant)
                                .font(DS.Typography.arabicBody)
                                .foregroundStyle(DS.Colors.secondaryText)
                                .environment(\.layoutDirection, .rightToLeft)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                    }
                } else {
                    Text("This entry has one canonical form.")
                        .font(DS.Typography.callout)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
        }
    }

    private func detailFact(_ value: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
            Text(value)
                .font(DS.Typography.bodyEmphasis)
                .foregroundStyle(DS.Colors.primaryText)
            Text(label)
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
        }
    }
}
