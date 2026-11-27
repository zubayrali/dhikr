import SwiftUI

struct DailyCount: Equatable, Identifiable {
    let date: Date
    let count: Int

    var id: TimeInterval { date.timeIntervalSince1970 }
}

/// Interactive daily bar chart in the XStats spirit: hover inspects, click opens
/// the day, arrows move an inspect cursor, Return opens, Escape releases focus.
struct InteractiveDailyBarChart: View {
    let bars: [DailyCount]
    let selectedDate: Date
    let calendar: Calendar
    let onSelect: (Date) -> Void

    @State private var hoveredIndex: Int?
    @State private var keyboardIndex: Int?
    @FocusState private var focused: Bool

    private var cursorIndex: Int? {
        if let keyboardIndex, bars.indices.contains(keyboardIndex) { return keyboardIndex }
        if let hoveredIndex, bars.indices.contains(hoveredIndex) { return hoveredIndex }
        return nil
    }

    private var maximum: Int {
        max(bars.map(\.count).max() ?? 0, 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = max(geometry.size.width, 1)
            let slotWidth = width / CGFloat(max(bars.count, 1))

            chart(width: width)
                .contentShape(Rectangle())
                .onContinuousHover { phase in
                    switch phase {
                    case .active(let location):
                        keyboardIndex = nil
                        hoveredIndex = index(at: location.x, slotWidth: slotWidth)
                    case .ended:
                        hoveredIndex = nil
                    }
                }
                .gesture(
                    SpatialTapGesture().onEnded { tap in
                        guard let index = index(at: tap.location.x, slotWidth: slotWidth) else { return }
                        keyboardIndex = index
                        focused = true
                        onSelect(bars[index].date)
                    }
                )
                .overlay(alignment: .topLeading) {
                    if let cursor = cursorIndex {
                        let anchor = (CGFloat(cursor) + 0.5) * slotWidth
                        let readoutWidth = min(150, width)
                        readout(bars[cursor])
                            .frame(width: readoutWidth)
                            .offset(x: min(max(0, anchor - readoutWidth / 2), max(0, width - readoutWidth)))
                    }
                }
        }
        .frame(height: 172)
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onChange(of: focused) { _, isFocused in
            if isFocused {
                keyboardIndex = keyboardIndex ?? hoveredIndex ?? selectedIndex ?? max(bars.count - 1, 0)
            } else if hoveredIndex == nil {
                keyboardIndex = nil
            }
        }
        .onKeyPress(keys: [.leftArrow, .rightArrow, .escape, .return], phases: [.down, .repeat]) { press in
            guard focused,
                  press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty
            else { return .ignored }
            switch press.key {
            case .leftArrow:
                moveCursor(by: -1)
            case .rightArrow:
                moveCursor(by: 1)
            case .escape:
                keyboardIndex = nil
                hoveredIndex = nil
                focused = false
            case .return:
                guard let cursor = cursorIndex else { return .ignored }
                onSelect(bars[cursor].date)
            default:
                return .ignored
            }
            return .handled
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Daily adhkar counts")
        .accessibilityValue(accessibilityValue)
        .accessibilityHint("Use left and right arrow keys to inspect days, Return to open a day")
        .accessibilityAdjustableAction { direction in
            switch direction {
            case .increment: moveCursor(by: 1)
            case .decrement: moveCursor(by: -1)
            @unknown default: break
            }
        }
    }

    private var selectedIndex: Int? {
        bars.firstIndex { calendar.isDate($0.date, inSameDayAs: selectedDate) }
    }

    private func chart(width: CGFloat) -> some View {
        Canvas { context, size in
            guard !bars.isEmpty, size.width > 0, size.height > 0 else { return }
            let slot = size.width / CGFloat(bars.count)
            let barWidth = max(3, min(30, slot * 0.58))
            let baseline: CGFloat = 8
            let usableHeight = size.height - baseline

            for (index, bar) in bars.enumerated() {
                let x = CGFloat(index) * slot + (slot - barWidth) / 2

                if index == cursorIndex {
                    let highlight = CGRect(
                        x: CGFloat(index) * slot + 1,
                        y: 0,
                        width: max(slot - 2, 1),
                        height: size.height
                    )
                    context.fill(
                        Path(roundedRect: highlight, cornerRadius: DS.Radius.small),
                        with: .color(DS.Colors.accent.opacity(0.08))
                    )
                }

                guard bar.count > 0 else {
                    let tickRect = CGRect(x: x, y: size.height - 2, width: barWidth, height: 2)
                    context.fill(
                        Path(roundedRect: tickRect, cornerRadius: 1),
                        with: .color(DS.Colors.chartTrack)
                    )
                    continue
                }

                let trackRect = CGRect(x: x, y: 0, width: barWidth, height: size.height)
                context.fill(
                    Path(roundedRect: trackRect, cornerRadius: min(DS.Radius.small, barWidth / 2)),
                    with: .color(DS.Colors.chartTrack)
                )

                let fraction = min(Double(bar.count) / Double(maximum), 1)
                let height = max(4, usableHeight * fraction)
                let rect = CGRect(
                    x: x,
                    y: size.height - height,
                    width: barWidth,
                    height: height
                )
                let isSelected = calendar.isDate(bar.date, inSameDayAs: selectedDate)
                context.fill(
                    Path(roundedRect: rect, cornerRadius: min(DS.Radius.small, barWidth / 2, height / 2)),
                    with: .color(isSelected ? DS.Colors.accent : DS.Colors.accent.opacity(0.68))
                )
            }
        }
    }

    private func readout(_ bar: DailyCount) -> some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
            Text(bar.date.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()))
                .font(DS.Typography.captionEmphasis)
                .foregroundStyle(DS.Colors.primaryText)
            Text("\(bar.count) counted")
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Colors.secondaryText)
                .monospacedDigit()
        }
        .padding(DS.Spacing.sm)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: DS.Radius.medium, style: .continuous)
                .strokeBorder(DS.Colors.hairline, lineWidth: DS.Layout.hairline)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func index(at x: CGFloat, slotWidth: CGFloat) -> Int? {
        guard slotWidth > 0, !bars.isEmpty else { return nil }
        let index = Int((x / slotWidth).rounded(.down))
        return bars.indices.contains(index) ? index : nil
    }

    private func moveCursor(by offset: Int) {
        guard !bars.isEmpty else { return }
        let current = keyboardIndex ?? hoveredIndex ?? selectedIndex ?? (offset > 0 ? -1 : bars.count)
        let next = max(0, min(bars.count - 1, current + offset))
        keyboardIndex = next
    }

    private var accessibilityValue: String {
        guard let cursor = cursorIndex else { return "No day selected" }
        let bar = bars[cursor]
        return "\(bar.date.formatted(date: .abbreviated, time: .omitted)): \(bar.count) counted"
    }
}
