import SwiftUI

/// Fixed non-lazy 6×7 month grid. Color intensity is relative to the visible
/// month's own maximum and empty days stay neutral: the calendar is a mirror,
/// not a scoreboard.
struct HistoryCalendarView: View {
    @ObservedObject var model: HistoryViewModel
    @FocusState private var navigationFocused: Bool

    private var weekdayNames: [String] {
        let symbols = model.calendar.shortWeekdaySymbols
        return (0..<7).map { offset in
            symbols[(model.calendar.firstWeekday - 1 + offset) % 7]
        }
    }

    var body: some View {
        VStack(spacing: DS.Spacing.sm) {
            HStack(spacing: DS.Spacing.xs) {
                ForEach(weekdayNames, id: \.self) { name in
                    Text(name)
                        .font(DS.Typography.captionEmphasis)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .frame(maxWidth: .infinity)
                }
            }

            VStack(spacing: DS.Spacing.xs) {
                ForEach(0..<6, id: \.self) { row in
                    HStack(spacing: DS.Spacing.xs) {
                        ForEach(0..<7, id: \.self) { column in
                            let index = row * 7 + column
                            if model.monthGridDates.indices.contains(index) {
                                dayCell(model.monthGridDates[index])
                            }
                        }
                    }
                }
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($navigationFocused)
        .onKeyPress(keys: [.leftArrow, .rightArrow, .space], phases: .down) { press in
            guard press.modifiers.intersection([.command, .option, .control, .shift]).isEmpty
            else { return .ignored }
            switch press.key {
            case .leftArrow:
                model.shiftMonth(by: -1)
            case .rightArrow:
                model.shiftMonth(by: 1)
            case .space:
                model.goToToday()
            default:
                return .ignored
            }
            return .handled
        }
        .onAppear {
            navigationFocused = true
        }
    }

    private func dayCell(_ date: Date) -> some View {
        let total = model.total(on: date)
        let intensity = model.intensity(on: date)
        let inMonth = model.isInDisplayedMonth(date)
        let selected = model.isSelected(date)
        let today = model.isToday(date)

        return Button {
            model.select(date)
        } label: {
            VStack(spacing: 3) {
                Text("\(model.calendar.component(.day, from: date))")
                    .font(.system(size: 13, weight: selected || today ? .semibold : .regular))
                    .foregroundStyle(inMonth ? DS.Colors.primaryText : DS.Colors.tertiaryText)
                if total > 0 {
                    Text("\(total)")
                        .font(DS.Typography.captionEmphasis)
                        .foregroundStyle(DS.Colors.accentStrong)
                        .monospacedDigit()
                } else {
                    Text("·")
                        .font(DS.Typography.caption)
                        .foregroundStyle(DS.Colors.quaternaryText)
                }
            }
            .frame(maxWidth: .infinity, minHeight: 50)
            .background {
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .fill(cellFill(total: total, intensity: intensity))
            }
            .overlay {
                RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous)
                    .strokeBorder(
                        selected ? DS.Colors.accent : (today ? DS.Colors.accent.opacity(0.45) : Color.clear),
                        lineWidth: selected ? 1.5 : 1
                    )
            }
            .opacity(inMonth ? 1 : 0.48)
            .contentShape(RoundedRectangle(cornerRadius: DS.Radius.small, style: .continuous))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(date.formatted(date: .complete, time: .omitted))
        .accessibilityValue(total > 0 ? "\(total) counted" : "No count")
    }

    private func cellFill(total: Int, intensity: Double) -> Color {
        guard total > 0 else { return Color.primary.opacity(0.04) }
        return DS.Colors.accent.opacity(0.11 + 0.30 * min(max(intensity, 0), 1))
    }
}
