import SwiftUI
import DhikrCore

/// The ambient dropdown content — bismillah-inspired design language:
/// GeezaPro Arabic typesetting, ring progress as the emotional center,
/// density that feels at home living under the menu bar all day.
struct SessionPanelView: View {
    @ObservedObject var controller: SessionController
    @State private var dhikrFormEditing: Dhikr??
    @State private var routineEditing: DhikrSet??

    var body: some View {
        VStack(spacing: 0) {
            Group {
                if controller.freeform != nil {
                    freeformSession
                } else if let engine = controller.engine {
                    activeSession(engine)
                } else {
                    pickerView
                }
            }
            .padding(16)

            footerBar
        }
        .frame(width: 300)
    }

    // MARK: - footer: input device picker + quit — always visible, both states

    private var footerBar: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 8) {
                Menu {
                    Button(action: { controller.selectInputDevice(uid: nil) }) {
                        HStack {
                            Text("System Default")
                            if controller.inputUsesSystemDefault {
                                Image(systemName: "checkmark")
                            }
                        }
                    }
                    Divider()
                    ForEach(controller.inputDevices, id: \.uid) { device in
                        Button(action: { controller.selectInputDevice(uid: device.uid) }) {
                            HStack {
                                Text(device.name)
                                if !controller.inputUsesSystemDefault && controller.selectedInputUID == device.uid {
                                    Image(systemName: "checkmark")
                                }
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "mic")
                            .font(.system(size: 10))
                        Text(controller.inputDeviceName.isEmpty
                             ? controller.deviceManager.resolveTargetName()
                             : controller.inputDeviceName)
                            .font(.system(size: 10))
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    .foregroundStyle(.secondary)
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .fixedSize()

                Spacer()

                Button(action: { SettingsWindowController.shared.show() }) {
                    Image(systemName: "gear")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Settings")

                Button(action: { (NSApp.delegate as? AppDelegate)?.quitGracefully() }) {
                    Image(systemName: "power")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .help("Quit Dhikr")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
        }
    }

    // MARK: - picker

    private var pickerView: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Dhikr")
                        .font(.system(size: 15, weight: .semibold))
                    Spacer()
                    if controller.streak > 0 {
                        Label("\(controller.streak)", systemImage: "flame.fill")
                            .foregroundStyle(.orange)
                            .font(.system(size: 12, weight: .medium))
                    }
                    if controller.todayTotal > 0 {
                        Text("\(controller.todayTotal) today")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }

                if let u = controller.unfinished {
                    Button(action: { controller.resumeUnfinished() }) {
                        HStack(spacing: 10) {
                            Image(systemName: "arrow.uturn.forward.circle.fill")
                                .font(.system(size: 20))
                                .foregroundStyle(.tint)
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Continue where you stopped")
                                    .font(.system(size: 12, weight: .semibold))
                                Text(u.mode == "freeform"
                                     ? "Free listening — \((u.freeformBlocks ?? []).map(\.count).reduce(0, +)) counted"
                                     : "\(u.setName) — \(u.counts.reduce(0, +))/\(u.targets.reduce(0, +))")
                                    .font(.system(size: 11))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                        }
                        .padding(9)
                        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 9))
                    }
                    .buttonStyle(.plain)
                }

                Button(action: { controller.startFreeform() }) {
                    HStack(spacing: 10) {
                        Image(systemName: "waveform.and.mic")
                            .font(.system(size: 18))
                            .foregroundStyle(.green)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Start listening")
                                .font(.system(size: 13, weight: .semibold))
                            Text("Recite freely — your adhkar are detected and counted")
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }
                    .padding(9)
                    .background(.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 9))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.bottom, 2)

                // MARK: custom — compositions. tasbih-after-prayer is the one
                // true builtin composition; everything else here is user-made.
                HStack {
                    Text("CUSTOM")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Button(action: { routineEditing = .some(nil) }) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Compose a routine")
                }
                .padding(.top, 4)

                if case .some(let editing) = routineEditing {
                    RoutineComposer(controller: controller, editing: editing) {
                        routineEditing = nil
                    }
                }

                ForEach(DhikrLibrary.sets) { set in
                    Button(action: { controller.startSession(set: set) }) {
                        HStack(spacing: 10) {
                            Text(set.steps.count > 1 ? "٣٣" : "١٠٠")
                                .font(.system(size: 13))
                                .foregroundStyle(.secondary)
                                .frame(width: 26)
                            Text(set.name)
                                .font(.system(size: 12, weight: .medium))
                                .lineLimit(1)
                            Spacer()
                            Text(set.steps.count > 1 ? "\(set.steps.count) steps" : "×\(set.steps.first?.target ?? 0)")
                                .font(.system(size: 9))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 5)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) {
                        Divider().padding(.leading, 44)
                    }
                    .contextMenu {
                        if set.id.hasPrefix("custom-set-") {
                            Button("Edit") { routineEditing = .some(set) }
                            Button("Delete", role: .destructive) { controller.deleteCustomSet(id: set.id) }
                        }
                    }
                }

                // MARK: adhkar — the full library. This list IS the detection
                // documentation: everything free listening understands.
                HStack {
                    Text("ADHKAR")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.tertiary)
                    Spacer()
                    Text("free listening understands all of these")
                        .font(.system(size: 8))
                        .foregroundStyle(.quaternary)
                    Button(action: { dhikrFormEditing = .some(nil) }) {
                        Image(systemName: "plus")
                            .font(.system(size: 9, weight: .bold))
                            .foregroundStyle(.secondary)
                    }
                    .buttonStyle(.plain)
                    .help("Add your own dhikr")
                }
                .padding(.top, 6)

                if case .some(let editing) = dhikrFormEditing {
                    CustomDhikrForm(controller: controller, editing: editing) {
                        dhikrFormEditing = nil
                    }
                }

                // userLibraryVersion is observed purely so the merged library
                // re-reads when customs change
                let _ = controller.userLibraryVersion
                ForEach(DhikrLibrary.adhkar) { dhikr in
                    Button(action: { controller.startSingle(dhikr, target: dhikr.defaultTarget) }) {
                        HStack(spacing: 8) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(dhikr.arabic)
                                    .font(.custom("GeezaPro", size: 13))
                                    .lineLimit(1)
                                    .truncationMode(.tail)
                                    .environment(\.layoutDirection, .rightToLeft)
                                if !dhikr.variants.isEmpty {
                                    Text("also: " + dhikr.variants.joined(separator: " · "))
                                        .font(.custom("GeezaPro", size: 9))
                                        .foregroundStyle(.quaternary)
                                        .lineLimit(1)
                                        .truncationMode(.tail)
                                        .environment(\.layoutDirection, .rightToLeft)
                                }
                            }
                            .frame(maxWidth: 150, alignment: .leading)
                            Text(dhikr.transliteration)
                                .font(.system(size: 10))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.tail)
                            Spacer(minLength: 2)
                            Text("×\(dhikr.defaultTarget)")
                                .font(.system(size: 9, weight: .medium))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 4)
                        .padding(.horizontal, 8)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .overlay(alignment: .bottom) {
                        Divider().padding(.leading, 8)
                    }
                    .contextMenu {
                        if dhikr.id.hasPrefix("custom-") {
                            Button("Edit") { dhikrFormEditing = .some(dhikr) }
                            Button("Delete", role: .destructive) { controller.deleteCustomDhikr(id: dhikr.id) }
                        }
                    }
                }
            }
            .padding(.trailing, 4)
        }
        .frame(maxHeight: 460)
    }

    // MARK: - free-form session (spec §7)

    /// Big count + label of the active block, per-dhikr totals strip, End control.
    /// No targets, no ring-fill — open-ended counting with 33/100 nudges.
    private var freeformSession: some View {
        VStack(spacing: 10) {
            HStack(spacing: 5) {
                if controller.listening {
                    Image(systemName: "mic.fill")
                        .foregroundStyle(.green)
                        .font(.system(size: 10))
                        .symbolEffect(.pulse)
                    Text("Listening freely")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                } else {
                    Image(systemName: "mic.slash")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text("Voice inactive")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            if controller.listening {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(.green.opacity(0.65))
                            .frame(width: geo.size.width * CGFloat(controller.audioLevel))
                    }
                }
                .frame(height: 3)
            }

            if let ff = controller.freeform, let active = ff.blocks.first(where: { $0.id == ff.activeBlockId }) {
                // active block: arabic + count — the emotional center
                if let dhikr = DhikrLibrary.dhikr(active.dhikrId) {
                    Text(dhikr.arabic)
                        .font(.custom("GeezaPro", size: 26))
                        .frame(maxWidth: .infinity)
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                    Text(ff.activeLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
                Button(action: { controller.tap() }) {
                    ZStack {
                        Circle().stroke(.quaternary, lineWidth: 5)
                        VStack(spacing: 0) {
                            Text("\(ff.activeDisplayCount)")
                                .font(.system(size: 36, weight: .bold, design: .rounded))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            // episode context only when it differs from the
                            // cumulative big number — i.e. when this dhikr has
                            // counted earlier in the session
                            if ff.activeEpisodeCount != ff.activeDisplayCount {
                                Text("open-ended · +\(ff.activeEpisodeCount) this run")
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text("open-ended")
                                    .font(.system(size: 9))
                                    .foregroundStyle(.secondary)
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
                        .foregroundStyle(.quaternary)
                        .padding(.top, 6)
                    Text("Recite a dhikr a few times")
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(.secondary)
                    Text("Counting starts once a rhythm is heard")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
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
                                    .font(.system(size: 13, weight: .semibold, design: .rounded))
                                    .monospacedDigit()
                                    .foregroundStyle(isActive ? .green : .primary)
                                Text(DhikrLibrary.dhikr(id)?.transliteration ?? id)
                                    .font(.system(size: 8))
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                    .padding(.horizontal, 2)
                }
                .frame(height: 30)
                .padding(.vertical, 2)
            }

            HStack(spacing: 10) {
                Button(action: { controller.endSession() }) {
                    Label("End", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
            }
            .buttonStyle(.bordered)

            if !controller.lastTranscript.isEmpty {
                Text(controller.lastTranscript)
                    .font(.system(size: 10))
                    .foregroundStyle(.quaternary)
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
                        .foregroundStyle(.green)
                        .font(.system(size: 10))
                        .symbolEffect(.pulse)
                    Text(controller.inputDeviceName.isEmpty
                         ? "Listening"
                         : controller.inputDeviceName)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                } else {
                    Image(systemName: "mic.slash")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                    Text(controller.voiceAvailable ? "Voice inactive" : "Tap mode")
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                }
                Spacer()
                // step position for multi-step sets
                if engine.steps.count > 1 {
                    Text("\(engine.currentStep + 1)/\(engine.steps.count)")
                        .font(.system(size: 10, weight: .medium))
                        .foregroundStyle(.tertiary)
                }
            }

            // input level meter
            if controller.listening {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.quaternary)
                        Capsule()
                            .fill(.green.opacity(0.65))
                            .frame(width: geo.size.width * CGFloat(controller.audioLevel))
                    }
                }
                .frame(height: 3)
            }

            // the dhikr — GeezaPro is the system's proper Arabic typeface
            if let dhikr = engine.currentDhikr {
                Text(dhikr.arabic)
                    .font(.custom("GeezaPro", size: 28))
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
                Text(dhikr.transliteration)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }

            // ring progress — the tap target and emotional center
            Button(action: { controller.tap() }) {
                ZStack {
                    Circle()
                        .stroke(.quaternary, lineWidth: 5)
                    Circle()
                        .trim(from: 0, to: CGFloat(controller.displayedCount) / CGFloat(max(1, engine.currentTarget)))
                        .stroke(.green, style: StrokeStyle(lineWidth: 5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .animation(.easeOut(duration: 0.25), value: controller.displayedCount)
                    VStack(spacing: 0) {
                        Text("\(controller.displayedCount)")
                            .font(.system(size: 34, weight: .bold, design: .rounded))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                        Text("of \(engine.currentTarget)")
                            .font(.system(size: 10))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(width: 108, height: 108)
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .overlay(alignment: .bottom) {
                Text("tap or press space")
                    .font(.system(size: 9))
                    .foregroundStyle(.quaternary)
                    .offset(y: 14)
            }
            .padding(.bottom, 12)

            // session controls
            HStack(spacing: 10) {
                Button(action: { controller.pauseToggle() }) {
                    Label(engine.paused ? "Resume" : "Pause",
                          systemImage: engine.paused ? "play.fill" : "pause.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
                Button(action: { controller.endSession() }) {
                    Label("End", systemImage: "stop.fill")
                        .font(.system(size: 11, weight: .medium))
                }
                .controlSize(.small)
            }
            .buttonStyle(.bordered)

            // live transcript — dimmed diagnostic line
            if !controller.lastTranscript.isEmpty {
                Text(controller.lastTranscript)
                    .font(.system(size: 10))
                    .foregroundStyle(.quaternary)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .environment(\.layoutDirection, .rightToLeft)
            }
        }
    }
}
