import SwiftUI
import AppKit
import DhikrCore

/// The native popover content. AppKit's NSPopover owns the arrow, material,
/// corners, and shadow; this view supplies only compact content and glass rows.
struct SessionPanelView: View {
    @ObservedObject var controller: SessionController
    var anchorScreen: NSScreen?

    @Environment(\.colorScheme) private var colorScheme
    @State private var adhkarSearch = ""
    @State private var selectedTab: PanelTab = .listen
    @State private var routinesContentHeight: CGFloat = 0
    @State private var adhkarContentHeight: CGFloat = 0
    @State private var editingDiscoveredId: String?
    @State private var editingDiscoveredDraft = ""
    @FocusState private var adhkarSearchFocused: Bool

    private enum PanelTab: String, CaseIterable, Identifiable {
        case listen
        case routines
        case adhkar

        var id: String { rawValue }

        var title: String {
            switch self {
            case .listen: "Listen"
            case .routines: "Routines"
            case .adhkar: "Adhkar"
            }
        }

        var systemImage: String {
            switch self {
            case .listen: "waveform"
            case .routines: "list.bullet.rectangle"
            case .adhkar: "book.closed"
            }
        }
    }

    private var hasActiveSession: Bool {
        controller.freeform != nil || controller.engine != nil
    }

    var body: some View {
        VStack(spacing: 12) {
            if hasActiveSession {
                activeSessionSurface
            } else {
                idleSurface
            }
            footerBar
        }
        .padding(.horizontal, 12)
        .padding(.top, 10)
        .padding(.bottom, 10)
        .frame(width: DS.Layout.panelWidth)
        .background(PopoverGlassSurface())
            }

    private var panelContentWidth: CGFloat {
        DS.Layout.panelWidth - 24
    }

    private var insetCardContentWidth: CGFloat {
        panelContentWidth - 16
    }

    private var maxPanelHeight: CGFloat {
        let screenHeight = anchorScreen?.visibleFrame.height
            ?? NSScreen.main?.visibleFrame.height
            ?? 760
        return max(360, screenHeight - 28)
    }

    private var chromeHeight: CGFloat {
        156
    }

    private var maxTabContentHeight: CGFloat {
        max(80, maxPanelHeight - chromeHeight)
    }

    private func cappedListHeight(measured: CGFloat, preferredMaximum: CGFloat, maximum: CGFloat) -> CGFloat {
        let naturalHeight = measured > 1 ? measured : preferredMaximum
        return min(naturalHeight, preferredMaximum, max(60, maximum))
    }

    private var routinesListHeight: CGFloat {
        cappedListHeight(
            measured: routinesContentHeight,
            preferredMaximum: 176,
            maximum: maxTabContentHeight - 28
        )
    }

    private var adhkarListHeight: CGFloat {
        cappedListHeight(
            measured: adhkarContentHeight,
            preferredMaximum: 240,
            maximum: maxTabContentHeight - 50
        )
    }

    // MARK: - idle popover

    private var idleSurface: some View {
        VStack(spacing: 12) {
            panelHeader
            tabBar
            tabContent
        }
    }

    private var panelHeader: some View {
        HStack(alignment: .center, spacing: 6) {
            Text("ذِكْر")
                .font(DS.Typography.arabicBody)
            Text("Dhikr")
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
            Spacer()
            if controller.streak > 0 {
                Label("\(controller.streak)", systemImage: "flame.fill")
                    .font(DS.Typography.captionEmphasis)
                    .foregroundStyle(.orange)
            }
            Text("\(controller.todayTotal) today")
                .font(DS.Typography.captionEmphasis)
                .foregroundStyle(DS.Colors.secondaryText)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(DS.Colors.popoverControlFill, in: Capsule())
        }
        .frame(height: 28)
    }

    private var tabBar: some View {
        HStack(spacing: 2) {
            ForEach(PanelTab.allCases) { tab in
                Button {
                    withAnimation(.easeOut(duration: 0.15)) {
                        selectedTab = tab
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: tab.systemImage)
                            .font(.system(size: 10, weight: .medium))
                        Text(tab.title)
                            .font(.system(size: 11, weight: .medium))
                    }
                    .foregroundStyle(selectedTab == tab ? DS.Colors.accent : DS.Colors.secondaryText)
                    .frame(maxWidth: .infinity)
                    .frame(height: 30)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(selectedTab == tab
                                  ? DS.Colors.accent.opacity(colorScheme == .dark ? 0.20 : 0.13)
                                  : Color.clear)
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selectedTab == tab ? .isSelected : [])
            }
        }
        .padding(4)
        .modifier(TabBarGlassOrFallback())
    }

    @ViewBuilder
    private var tabContent: some View {
        switch selectedTab {
        case .listen:
            listenTab
        case .routines:
            routinesTab
        case .adhkar:
            adhkarTab
        }
    }

    // MARK: - Listen tab

    private var listenTab: some View {
        VStack(spacing: 10) {
            if let unfinished = controller.unfinished {
                resumeBanner(unfinished)
            }
            startListeningCard
        }
    }

    private func resumeBanner(_ unfinished: PersistedSession) -> some View {
        PopoverGlassCard(padding: 0) {
            Button(action: { controller.resumeUnfinished() }) {
                PopoverHoverableRow {
                    HStack(spacing: 10) {
                        Image(systemName: "arrow.uturn.forward.circle.fill")
                            .font(.system(size: 20))
                            .foregroundStyle(DS.Colors.accent)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Continue where you stopped")
                                .font(DS.Typography.bodyEmphasis)
                            HStack(spacing: 5) {
                                Text(unfinished.mode == "freeform" ? "Free listening" : unfinished.setName)
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                Text(unfinished.mode == "freeform"
                                     ? "\((unfinished.freeformBlocks ?? []).map(\.count).reduce(0, +)) counted"
                                     : "\(unfinished.counts.reduce(0, +))/\(unfinished.targets.reduce(0, +))")
                                    .layoutPriority(1)
                                    .monospacedDigit()
                            }
                            .font(DS.Typography.callout)
                            .foregroundStyle(DS.Colors.secondaryText)
                        }
                        Spacer()
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 9)
                }
            }
            .buttonStyle(.plain)
        }
    }

    private var startListeningCard: some View {
        PopoverGlassCard(padding: 0) {
            VStack(spacing: 0) {
                Button(action: { controller.startFreeform() }) {
                    PopoverHoverableRow {
                        HStack(spacing: 10) {
                            ZStack {
                                Circle()
                                    .fill(DS.Colors.accent.opacity(0.14))
                                Image(systemName: "waveform.and.mic")
                                    .font(.system(size: 16, weight: .medium))
                                    .foregroundStyle(DS.Colors.accent)
                            }
                            .frame(width: 34, height: 34)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Start listening")
                                    .font(DS.Typography.bodyEmphasis)
                                Text("Recite freely — your adhkar are detected and counted")
                                    .font(DS.Typography.footnote)
                                    .foregroundStyle(DS.Colors.secondaryText)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer()
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 10)
                    }
                }
                .buttonStyle(.plain)

                Divider()

                inputDeviceRow
                    .padding(.horizontal, 10)
            }
        }
    }

    private static let systemDefaultInputTag = "__dhikr_system_default_input__"

    private var inputDeviceSelection: Binding<String> {
        Binding(
            get: {
                controller.inputUsesSystemDefault
                    ? Self.systemDefaultInputTag
                    : (controller.selectedInputUID ?? Self.systemDefaultInputTag)
            },
            set: { newValue in
                controller.selectInputDevice(uid: newValue == Self.systemDefaultInputTag ? nil : newValue)
            }
        )
    }

    private var inputDeviceDisplayName: String {
        controller.inputDeviceName.isEmpty
            ? controller.deviceManager.resolveTargetName()
            : controller.inputDeviceName
    }

    private var inputDeviceRow: some View {
        HStack(spacing: 8) {
            Image(systemName: "mic")
                .font(.system(size: 11))
                .foregroundStyle(DS.Colors.secondaryText)
                .frame(width: 16)
            Text("Input")
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
            Spacer(minLength: 8)
            Picker(selection: inputDeviceSelection) {
                Text("System Default").tag(Self.systemDefaultInputTag)
                Divider()
                ForEach(controller.inputDevices, id: \.uid) { device in
                    Text(device.name).tag(device.uid)
                }
            } label: {
                Text(inputDeviceDisplayName)
            }
            .pickerStyle(.menu)
            .labelsHidden()
            .controlSize(.small)
            .frame(maxWidth: 168)
        }
        .frame(maxWidth: .infinity, minHeight: 32, alignment: .leading)
    }

    // MARK: - Routines tab

    private var routinesTab: some View {
        PopoverGlassCard(padding: 0) {
            VStack(spacing: 0) {
                OverlayScrollView(measuredHeight: $routinesContentHeight) {
                    VStack(spacing: 0) {
                        // userLibraryVersion is observed purely so the merged
                        // library re-reads when customs change
                        let _ = controller.userLibraryVersion
                        let sets = DhikrLibrary.sets
                        ForEach(sets.indices, id: \.self) { index in
                            routineRow(sets[index], showsDivider: index < sets.count - 1)
                        }
                    }
                    .padding(.vertical, 2)
                    .frame(width: panelContentWidth)
                }
                .frame(width: panelContentWidth, height: routinesListHeight)

                Divider()

                Button(action: { openMainWindow(.routines) }) {
                    PopoverHoverableRow {
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.system(size: 10))
                            Text("Manage in Routines…")
                                .font(DS.Typography.footnote)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.system(size: 8, weight: .semibold))
                        }
                        .foregroundStyle(DS.Colors.secondaryText)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func routineRow(_ set: DhikrSet, showsDivider: Bool) -> some View {
        Button(action: { controller.startSession(set: set) }) {
            PopoverHoverableRow {
                HStack(spacing: 10) {
                    Text(set.steps.count > 1 ? "٣٣" : "١٠٠")
                        .font(.system(size: 13))
                        .foregroundStyle(DS.Colors.secondaryText)
                        .frame(width: 26)
                    Text(set.name)
                        .font(DS.Typography.bodyEmphasis)
                        .lineLimit(1)
                    Spacer()
                    Text(set.steps.count > 1 ? "\(set.steps.count) steps" : "×\(set.steps.first?.target ?? 0)")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Colors.tertiaryText)
                }
                .padding(.vertical, 5)
                .padding(.horizontal, 10)
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider()
                    .padding(.leading, 44)
            }
        }
        .contextMenu {
            if set.id.hasPrefix("custom-set-") {
                Button("Edit in Routines") { openMainWindow(.routines) }
            }
        }
    }

    // MARK: - Adhkar tab

    private var adhkarTab: some View {
        PopoverGlassCard(padding: 8) {
            VStack(spacing: 8) {
                searchField
                if filteredAdhkar.isEmpty {
                    VStack(spacing: 5) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 18))
                            .foregroundStyle(DS.Colors.quaternaryText)
                        Text("No adhkar match your search")
                            .font(DS.Typography.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 28)
                } else {
                    OverlayScrollView(measuredHeight: $adhkarContentHeight) {
                        VStack(spacing: 0) {
                            // userLibraryVersion is observed purely so the merged
                            // library re-reads when customs change
                            let _ = controller.userLibraryVersion
                            let rows = filteredAdhkar
                            ForEach(rows.indices, id: \.self) { index in
                                adhkarRow(rows[index], showsDivider: index < rows.count - 1)
                            }
                        }
                        .padding(.vertical, 2)
                        .frame(width: insetCardContentWidth)
                    }
                    .frame(width: insetCardContentWidth, height: adhkarListHeight)
                }
            }
        }
    }

    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(DS.Colors.tertiaryText)
            TextField("Search adhkar", text: $adhkarSearch)
                .textFieldStyle(.plain)
                .font(DS.Typography.callout)
                .focused($adhkarSearchFocused)
            if !adhkarSearch.isEmpty {
                Button(action: { adhkarSearch = "" }) {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundStyle(DS.Colors.tertiaryText)
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 8)
        .frame(height: 26)
        .background(DS.Colors.popoverControlFill, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(adhkarSearchFocused ? DS.Colors.accent.opacity(0.45) : DS.Colors.popoverHairline, lineWidth: 0.7)
        )
    }

    private func adhkarRow(_ dhikr: Dhikr, showsDivider: Bool) -> some View {
        Button(action: { controller.startSingle(dhikr, target: dhikr.defaultTarget) }) {
            PopoverHoverableRow {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(dhikr.arabic)
                            .font(DS.Typography.arabicCaption)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .environment(\.layoutDirection, .rightToLeft)
                        if !dhikr.variants.isEmpty {
                            Text("also: " + dhikr.variants.joined(separator: " · "))
                                .font(DS.Typography.caption)
                                .foregroundStyle(DS.Colors.quaternaryText)
                                .lineLimit(1)
                                .truncationMode(.tail)
                                .environment(\.layoutDirection, .rightToLeft)
                        }
                    }
                    .frame(width: 142, alignment: .leading)
                    Text(dhikr.transliteration)
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Spacer(minLength: 2)
                    Text("×\(dhikr.defaultTarget)")
                        .font(DS.Typography.captionEmphasis)
                        .foregroundStyle(DS.Colors.tertiaryText)
                }
                .padding(.vertical, 4)
                .padding(.horizontal, 8)
            }
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottom) {
            if showsDivider {
                Divider()
                    .padding(.leading, 8)
            }
        }
        .contextMenu {
            if dhikr.id.hasPrefix("custom-") {
                Button("Edit in Adhkar") { openMainWindow(.adhkar) }
            }
        }
    }

    private var filteredAdhkar: [Dhikr] {
        let query = adhkarSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return DhikrLibrary.adhkar }
        return DhikrLibrary.adhkar.filter {
            $0.arabic.localizedCaseInsensitiveContains(query)
                || $0.transliteration.localizedCaseInsensitiveContains(query)
                || $0.variants.contains { $0.localizedCaseInsensitiveContains(query) }
        }
    }

    // MARK: - footer

    private var footerBar: some View {
        HStack(spacing: 8) {
            PopoverPillButton(title: "History", systemImage: "calendar") {
                openMainWindow(.history)
            }
            PopoverPillButton(title: "Settings", systemImage: "gearshape") {
                openMainWindow(.settings)
            }
            PopoverPillButton(title: "Quit", systemImage: "power") {
                (NSApp.delegate as? AppDelegate)?.quitGracefully()
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .padding(.top, 4)
    }

    private func openMainWindow(_ section: MainWindowSection) {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.closePopover()
        delegate.openMainWindow(section: section)
    }

    private func openSaveDiscovered(discoveredId: String?, arabic: String) {
        guard let delegate = NSApp.delegate as? AppDelegate else { return }
        delegate.showSaveDiscovered(discoveredId: discoveredId, arabic: arabic)
    }

    private func freeformTotalsLabel(for id: String, ff: SessionController.FreeformSessionState) -> String {
        if let dhikr = DhikrLibrary.dhikr(id) {
            return dhikr.transliteration.isEmpty ? dhikr.arabic : dhikr.transliteration
        }
        return ff.discoveredLabels[id] ?? id
    }

    // MARK: - active session surface

    private var activeSessionSurface: some View {
        PopoverGlassCard(padding: 12) {
            Group {
                if controller.freeform != nil {
                    freeformSession
                } else if let engine = controller.engine {
                    activeSession(engine)
                }
            }
        }
    }

    // MARK: - free-form session (spec §7)

    /// Big count + label of the active block, per-dhikr totals strip, End control.
    /// No targets, no ring-fill — open-ended counting with 33/100 nudges.
    private var freeformSession: some View {
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                if controller.listening {
                    Image(systemName: "mic.fill")
                        .foregroundStyle(DS.Colors.accent)
                        .font(DS.Typography.footnote)
                        .symbolEffect(.pulse)
                    Text(controller.micReady ? "Listening freely" : "Starting mic…")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                } else {
                    Image(systemName: "mic.slash")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                    Text("Voice inactive")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                Spacer()
            }

            if controller.listening {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(DS.Colors.chartTrack)
                        Capsule()
                            .fill(DS.Colors.accent.opacity(0.65))
                            .frame(width: geo.size.width * CGFloat(controller.audioLevel))
                    }
                }
                .frame(height: 3)
            }

            if let ff = controller.freeform, let active = ff.blocks.first(where: { $0.id == ff.activeBlockId }) {
                // active block: arabic + count — the emotional center
                Text(ff.activeArabic)
                    .font(DS.Typography.arabicTitle)
                    .frame(maxWidth: .infinity)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                Text(ff.activeIsDiscovered ? "Discovered phrase" : ff.activeLabel)
                    .font(DS.Typography.callout)
                    .foregroundStyle(DS.Colors.secondaryText)
                if ff.activeIsDiscovered {
                    if editingDiscoveredId == active.dhikrId {
                        HStack(spacing: 6) {
                            TextField("Phrase", text: $editingDiscoveredDraft)
                                .textFieldStyle(.roundedBorder)
                                .environment(\.layoutDirection, .rightToLeft)
                            Button("Apply") {
                                controller.editDiscoveredArabic(discoveredId: active.dhikrId, arabic: editingDiscoveredDraft)
                                editingDiscoveredId = nil
                            }
                            .disabled(ArabicNormalize.compact(editingDiscoveredDraft).count < CandidateExtractor.minimumFormLength)
                            Button("Cancel") { editingDiscoveredId = nil }
                        }
                        .controlSize(.small)
                    } else {
                        HStack(spacing: 6) {
                            Button("Save to Library") {
                                openSaveDiscovered(discoveredId: active.dhikrId, arabic: ff.activeArabic)
                            }
                            Button("Edit") {
                                editingDiscoveredId = active.dhikrId
                                editingDiscoveredDraft = ff.activeArabic
                            }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                }
                Button(action: { controller.tap() }) {
                    ZStack {
                        Circle().stroke(DS.Colors.chartTrack, lineWidth: 5)
                        VStack(spacing: 0) {
                            Text("\(ff.activeDisplayCount)")
                                .font(DS.Typography.count)
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            // episode context only when it differs from the
                            // cumulative big number — i.e. when this dhikr has
                            // counted earlier in the session
                            if ff.activeEpisodeCount != ff.activeDisplayCount {
                                Text("open-ended · +\(ff.activeEpisodeCount) this run")
                                    .font(DS.Typography.caption)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            } else {
                                Text("open-ended")
                                    .font(DS.Typography.caption)
                                    .foregroundStyle(DS.Colors.secondaryText)
                            }
                        }
                    }
                    .frame(width: 108, height: 108)
                    .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 4)
            } else {
                // awaiting first detection — cold-start gate means the first
                // rhythmically-confirmed repetition pair opens the first block
                VStack(spacing: 6) {
                    Image(systemName: "ear")
                        .font(.system(size: 26))
                        .foregroundStyle(DS.Colors.quaternaryText)
                        .padding(.top, 6)
                    Text("Recite a dhikr a few times")
                        .font(DS.Typography.bodyEmphasis)
                        .foregroundStyle(DS.Colors.secondaryText)
                    Text("Counting starts once a rhythm is heard")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.tertiaryText)
                }
                .frame(height: 110)
            }

            // per-dhikr totals strip — cumulative across blocks (spec §5).
            // ALL tracked adhkar are shown (horizontally scrollable when they
            // overflow) — capping the list hid exactly the active dhikr when
            // it was the 5th, which read as "not being tracked".
            if let ff = controller.freeform, !ff.totalsByDhikr.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(Array(ff.totalsByDhikr.sorted { $0.value > $1.value }), id: \.key) { id, total in
                            let isActive = ff.blocks.first(where: { $0.id == ff.activeBlockId })?.dhikrId == id
                            VStack(spacing: 1) {
                                Text("\(total)")
                                    .font(DS.Typography.bodyEmphasis)
                                    .monospacedDigit()
                                    .foregroundStyle(isActive ? .green : .primary)
                                Text(freeformTotalsLabel(for: id, ff: ff))
                                    .font(DS.Typography.caption)
                                    .foregroundStyle(DS.Colors.secondaryText)
                                    .lineLimit(1)
                            }
                            .contextMenu {
                                if id.hasPrefix("discovered-") {
                                    Button("Edit Phrase") {
                                        editingDiscoveredId = id
                                        editingDiscoveredDraft = freeformTotalsLabel(for: id, ff: ff)
                                    }
                                    Button("Save to Library") {
                                        openSaveDiscovered(discoveredId: id, arabic: freeformTotalsLabel(for: id, ff: ff))
                                    }
                                    let targets = ff.totalsByDhikr.keys.filter { $0 != id }.sorted()
                                    if !targets.isEmpty {
                                        Menu("Merge into…") {
                                            ForEach(targets, id: \.self) { targetId in
                                                Button(freeformTotalsLabel(for: targetId, ff: ff)) {
                                                    controller.mergeDiscovered(from: id, into: targetId)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 30)
                .padding(.vertical, 2)
            }

            // Context-menu edits are chip-scoped, not active-block-scoped. The
            // editor therefore lives below the totals strip so a non-active
            // discovered chip can actually be corrected.
            if let ff = controller.freeform,
               let editingId = editingDiscoveredId,
               ff.totalsByDhikr[editingId] != nil,
               ff.blocks.first(where: { $0.id == ff.activeBlockId })?.dhikrId != editingId {
                HStack(spacing: 6) {
                    TextField("Phrase", text: $editingDiscoveredDraft)
                        .textFieldStyle(.roundedBorder)
                        .environment(\.layoutDirection, .rightToLeft)
                    Button("Apply") {
                        controller.editDiscoveredArabic(discoveredId: editingId, arabic: editingDiscoveredDraft)
                        editingDiscoveredId = nil
                    }
                    .disabled(ArabicNormalize.compact(editingDiscoveredDraft).count < CandidateExtractor.minimumFormLength)
                    Button("Cancel") { editingDiscoveredId = nil }
                }
                .controlSize(.small)
            }

            HStack(spacing: 10) {
                Button(action: { controller.endSession() }) {
                    Label("End", systemImage: "stop.fill")
                        .font(DS.Typography.callout)
                }
                .controlSize(.small)
            }
            .buttonStyle(.bordered)

            if !controller.lastTranscript.isEmpty {
                Text(controller.lastTranscript)
                    .font(DS.Typography.footnote)
                    .foregroundStyle(DS.Colors.quaternaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .rightToLeft)
            }
        }
    }

    // MARK: - active session

    private func activeSession(_ engine: SessionEngine) -> some View {
        VStack(spacing: 10) {
            // listening state + input device
            HStack(spacing: 5) {
                if controller.listening {
                    Image(systemName: "mic.fill")
                        .foregroundStyle(DS.Colors.accent)
                        .font(DS.Typography.footnote)
                        .symbolEffect(.pulse)
                    Text(!controller.micReady ? "Starting mic…"
                         : controller.inputDeviceName.isEmpty ? "Listening"
                         : controller.inputDeviceName)
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Image(systemName: "mic.slash")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                    Text(controller.voiceAvailable ? "Voice inactive" : "Tap mode")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
                Spacer()
                // step position for multi-step sets
                if engine.steps.count > 1 {
                    Text("\(engine.currentStep + 1)/\(engine.steps.count)")
                        .font(DS.Typography.footnote)
                        .foregroundStyle(DS.Colors.tertiaryText)
                }
            }

            // input level meter
            if controller.listening {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(DS.Colors.chartTrack)
                        Capsule()
                            .fill(DS.Colors.accent.opacity(0.65))
                            .frame(width: geo.size.width * CGFloat(controller.audioLevel))
                    }
                }
                .frame(height: 3)
            }

            // the dhikr — GeezaPro is the system's proper Arabic typeface
            if let dhikr = engine.currentDhikr {
                Text(dhikr.arabic)
                    .font(DS.Typography.arabicDisplay)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                Text(dhikr.transliteration)
                    .font(DS.Typography.callout)
                    .foregroundStyle(DS.Colors.secondaryText)
            }

            // ring progress — the tap target and emotional center
            Button(action: { controller.tap() }) {
                ZStack {
                    Circle()
                        .stroke(DS.Colors.chartTrack, lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: CGFloat(controller.displayedCount) / CGFloat(max(1, engine.currentTarget)))
                        .stroke(DS.Colors.accent, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.25), value: controller.displayedCount)
                    VStack(spacing: 0) {
                        Text("\(controller.displayedCount)")
                            .font(DS.Typography.count)
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("of \(engine.currentTarget)")
                            .font(DS.Typography.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                    }
                }
                .frame(width: 108, height: 108)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) {
                Text("tap or press space")
                    .font(DS.Typography.caption)
                    .foregroundStyle(DS.Colors.quaternaryText)
                    .offset(y: 14)
            }
            .padding(.bottom, 12)

            // session controls
            HStack(spacing: 10) {
                Button(action: { controller.pauseToggle() }) {
                    Label(engine.paused ? "Resume" : "Pause",
                          systemImage: engine.paused ? "play.fill" : "pause.fill")
                        .font(DS.Typography.callout)
                }
                .controlSize(.small)
                Button(action: { controller.endSession() }) {
                    Label("End", systemImage: "stop.fill")
                        .font(DS.Typography.callout)
                }
                .controlSize(.small)
            }
            .buttonStyle(.bordered)

            // live transcript — dimmed diagnostic line
            if !controller.lastTranscript.isEmpty {
                Text(controller.lastTranscript)
                    .font(DS.Typography.footnote)
                    .foregroundStyle(DS.Colors.quaternaryText)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .rightToLeft)
            }
        }
    }
}

// MARK: - popover-local glass components

/// Card-scale chrome surfaces (the tab bar container) use real glass on
/// macOS 26+ so the whole panel responds to the system glass level as one
/// material family; pre-26 keeps the hand-tuned translucent fill + hairline.
private struct TabBarGlassOrFallback: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        if #available(macOS 26.0, *) {
            content.glassEffect(.regular, in: shape)
        } else {
            content
                .background(shape.fill(DS.Colors.popoverCardFill))
                .overlay(shape.strokeBorder(DS.Colors.popoverHairline, lineWidth: 0.7))
        }
    }
}

private struct PopoverGlassSurface: View {
    var body: some View {
        if #available(macOS 26.0, *) {
            // Real system glass: transparency follows System Settings >
            // Appearance like every native panel. The popover balloon clips
            // it to shape, so no fixed-alpha overlay is wanted or needed.
            PanelGlassBackdrop()
                .ignoresSafeArea()
        } else {
            Color.clear
        }
    }
}

private struct PopoverGlassCard<Content: View>: View {
    private let padding: CGFloat
    private let cornerRadius: CGFloat
    private let content: Content

    init(
        padding: CGFloat = 10,
        cornerRadius: CGFloat = DS.Radius.medium,
        @ViewBuilder content: () -> Content
    ) {
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.content = content()
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        if #available(macOS 26.0, *) {
            // Glass cards on the glass panel: each renders real system glass
            // and adapts with the system glass level. No hand-drawn hairline —
            // glass owns its own edge treatment.
            content
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .glassEffect(.regular, in: shape)
        } else {
            content
                .padding(padding)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(DS.Colors.popoverCardFill))
                .clipShape(shape)
                .overlay(shape.strokeBorder(DS.Colors.popoverHairline, lineWidth: 0.7))
        }
    }
}

private struct PopoverPillButton: View {
    let title: String
    let systemImage: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
                .font(.system(size: 11, weight: .medium))
                .lineLimit(1)
                .truncationMode(.tail)
                .minimumScaleFactor(0.78)
                .labelStyle(.titleAndIcon)
                .foregroundStyle(hovering ? DS.Colors.primaryText : DS.Colors.secondaryText)
                .padding(.horizontal, 8)
                .frame(maxWidth: .infinity, minHeight: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(hovering ? DS.Colors.popoverControlFill : DS.Colors.popoverCardFill)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(DS.Colors.popoverHairline, lineWidth: 0.7)
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        }
        .buttonStyle(PopoverPillButtonStyle())
        .onHover { hovering = $0 }
    }
}

private struct PopoverPillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(configuration.isPressed ? 0.72 : 1)
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
    }
}

private struct PopoverHoverableRow<Content: View>: View {
    @State private var hovering = false
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color.primary.opacity(hovering ? 0.06 : 0))
                    .padding(3)
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
