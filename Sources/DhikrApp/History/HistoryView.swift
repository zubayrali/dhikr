import SwiftUI
import DhikrCore

struct HistoryView: View {
    @ObservedObject var controller: SessionController
    let onSaveDiscovered: ((String?, String) -> Void)?
    @StateObject private var model = HistoryViewModel()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Spacing.lg) {
                calendarCard
                chartCard
                dayBreakdownCard
            }
            .frame(maxWidth: 760)
            .padding(DS.Spacing.xl)
            .frame(maxWidth: .infinity)
        }
        .scrollBounceBehavior(.basedOnSize)
        .dhikrSoftTopScrollEdge()
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .onAppear { model.reload() }
        .onChange(of: controller.todayTotal) { _, _ in model.reload() }
        .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged)) { _ in
            model.reload()
        }
    }

    private var calendarCard: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                CardHeader(model.monthTitle, subtitle: "Color follows your own month — count is the only measure") {
                    HStack(spacing: DS.Spacing.xs) {
                        Button {
                            model.shiftMonth(by: -1)
                        } label: {
                            Image(systemName: "chevron.left")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .help("Previous month")

                        Button("Today") { model.goToToday() }
                            .controlSize(.small)

                        Button {
                            model.shiftMonth(by: 1)
                        } label: {
                            Image(systemName: "chevron.right")
                        }
                        .buttonStyle(.borderless)
                        .controlSize(.small)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .help("Next month")
                    }
                }

                HStack(spacing: DS.Spacing.md) {
                    summaryFact("\(model.monthAnalytics.totalCount)", label: "counted this month")
                    summaryFact("\(model.monthAnalytics.activeDays)", label: "active days")
                }

                HistoryCalendarView(model: model)
            }
        }
    }

    private func summaryFact(_ value: String, label: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.xs) {
            Text(value)
                .font(DS.Typography.bodyEmphasis)
                .foregroundStyle(DS.Colors.primaryText)
                .monospacedDigit()
            Text(label)
                .font(DS.Typography.footnote)
                .foregroundStyle(DS.Colors.secondaryText)
        }
    }

    private var chartCard: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                CardHeader("Daily count", subtitle: chartSubtitle) {
                    Picker("Range", selection: $model.chartMode) {
                        ForEach(HistoryViewModel.ChartMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    .labelsHidden()
                    .frame(width: 148)
                }

                InteractiveDailyBarChart(
                    bars: model.chartDates.map { DailyCount(date: $0, count: model.total(on: $0)) },
                    selectedDate: model.selectedDate,
                    calendar: model.calendar,
                    onSelect: { model.select($0) }
                )

                HStack {
                    Text(chartStartLabel)
                    Spacer()
                    Text(chartEndLabel)
                }
                .font(DS.Typography.caption)
                .foregroundStyle(DS.Colors.tertiaryText)
                .environment(\.layoutDirection, .leftToRight)
            }
        }
    }

    private var chartSubtitle: String {
        switch model.chartMode {
        case .week: "The week containing the selected day"
        case .month: "Every day in the visible month"
        }
    }

    private var chartStartLabel: String {
        model.chartDates.first?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    private var chartEndLabel: String {
        model.chartDates.last?.formatted(date: .abbreviated, time: .omitted) ?? ""
    }

    private var dayBreakdownCard: some View {
        Card {
            VStack(alignment: .leading, spacing: DS.Spacing.md) {
                let entry = model.entry(on: model.selectedDate)
                let total = entry?.log.total ?? 0
                CardHeader(
                    model.selectedDate.formatted(date: .complete, time: .omitted),
                    subtitle: total > 0 ? "\(total) counted" : "No adhkar counted"
                ) {
                    if model.isToday(model.selectedDate), controller.todayTotal > 0 {
                        Text("\(controller.todayTotal) today")
                            .font(DS.Typography.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                            .monospacedDigit()
                    }
                }

                if let entry, !entry.log.totalByDhikr.isEmpty {
                    let rows = entry.log.totalByDhikr
                        .filter { $0.value > 0 }
                        .sorted { lhs, rhs in
                            if lhs.value != rhs.value { return lhs.value > rhs.value }
                            return lhs.key < rhs.key
                        }
                    let maximum = max(rows.map(\.value).max() ?? 1, 1)
                    ForEach(rows, id: \.key) { dhikrId, count in
                        let display = HistoryViewModel.dayDhikrDisplay(for: dhikrId, entry: entry)
                        DayDhikrRow(
                            dhikr: display.dhikr,
                            dhikrId: dhikrId,
                            discoveredLabel: display.discoveredLabel,
                            count: count,
                            fraction: Double(count) / Double(maximum),
                            onSaveDiscovered: saveDiscoveredAction(display: display)
                        )
                    }
                } else {
                    Text("This day is quiet in the record.")
                        .font(DS.Typography.callout)
                        .foregroundStyle(DS.Colors.secondaryText)
                }
            }
        }
    }

    private func saveDiscoveredAction(display: HistoryDayDhikrDisplay) -> (() -> Void)? {
        guard display.canSaveDiscovered,
              let label = display.discoveredLabel,
              let onSaveDiscovered
        else { return nil }
        return { onSaveDiscovered(nil, label) }
    }
}

private struct DayDhikrRow: View {
    let dhikr: Dhikr?
    let dhikrId: String
    let discoveredLabel: String?
    let count: Int
    let fraction: Double
    let onSaveDiscovered: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Spacing.xs) {
            HStack(alignment: .firstTextBaseline, spacing: DS.Spacing.md) {
                VStack(alignment: .leading, spacing: 1) {
                    if let dhikr {
                        Text(dhikr.arabic)
                            .font(DS.Typography.arabicBody)
                            .environment(\.layoutDirection, .rightToLeft)
                        Text(dhikr.transliteration)
                            .font(DS.Typography.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                    } else if let discoveredLabel {
                        Text(discoveredLabel)
                            .font(DS.Typography.arabicBody)
                            .environment(\.layoutDirection, .rightToLeft)
                        Text("Discovered phrase")
                            .font(DS.Typography.footnote)
                            .foregroundStyle(DS.Colors.secondaryText)
                    } else {
                        Text(dhikrId)
                            .font(DS.Typography.bodyEmphasis)
                    }
                }
                Spacer()
                if let onSaveDiscovered {
                    Button("Save", action: onSaveDiscovered)
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
                Text("\(count)")
                    .font(DS.Typography.bodyEmphasis)
                    .foregroundStyle(DS.Colors.primaryText)
                    .monospacedDigit()
            }
            ProgressTrack(value: fraction, showsTrack: false)
        }
        .padding(.vertical, DS.Spacing.xxs)
    }
}
