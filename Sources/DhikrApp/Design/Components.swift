import SwiftUI

struct Card<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        content
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                .quaternary.opacity(0.35),
                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
            )
    }
}

struct CardHeader<Trailing: View>: View {
    private let title: String
    private let subtitle: String?
    private let trailing: Trailing

    init(
        _ title: String,
        subtitle: String? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.subtitle = subtitle
        self.trailing = trailing()
    }

    var body: some View {
        HStack(alignment: .center, spacing: DS.Spacing.md) {
            VStack(alignment: .leading, spacing: DS.Spacing.xxs) {
                Text(title)
                    .font(DS.Typography.headline)
                    .foregroundStyle(DS.Colors.primaryText)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(DS.Typography.subheadline)
                        .foregroundStyle(DS.Colors.secondaryText)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: DS.Spacing.md)
            trailing
        }
    }
}

extension CardHeader where Trailing == EmptyView {
    init(_ title: String, subtitle: String? = nil) {
        self.init(title, subtitle: subtitle) { EmptyView() }
    }
}

struct ProgressTrack: View {
    private let value: Double
    private let tint: Color
    private let trackTint: Color
    private let height: CGFloat
    private let showsTrack: Bool

    init(
        value: Double,
        tint: Color = DS.Colors.accent,
        trackTint: Color = DS.Colors.chartTrack,
        height: CGFloat = 3,
        showsTrack: Bool = true
    ) {
        self.value = value
        self.tint = tint
        self.trackTint = trackTint
        self.height = height
        self.showsTrack = showsTrack
    }

    private var clampedValue: CGFloat {
        CGFloat(min(max(value, 0), 1))
    }

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                if showsTrack {
                    Capsule().fill(trackTint)
                }
                Capsule()
                    .fill(tint)
                    .frame(width: proxy.size.width * clampedValue)
            }
        }
        .frame(height: height)
        .accessibilityHidden(true)
    }
}

struct HairlineDivider: View {
    private let axis: Axis
    private let color: Color
    private let thickness: CGFloat

    init(
        axis: Axis = .horizontal,
        color: Color = DS.Colors.hairline,
        thickness: CGFloat = DS.Layout.hairline
    ) {
        self.axis = axis
        self.color = color
        self.thickness = thickness
    }

    var body: some View {
        Group {
            if axis == .horizontal {
                color
                    .frame(height: thickness)
                    .frame(maxWidth: .infinity)
            } else {
                color
                    .frame(width: thickness)
                    .frame(maxHeight: .infinity)
            }
        }
        .accessibilityHidden(true)
    }
}
