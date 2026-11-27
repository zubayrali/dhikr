import AppKit
import SwiftUI

struct OverlayScrollView<Content: View>: NSViewRepresentable {
    @Binding var measuredHeight: CGFloat
    private let content: Content

    init(measuredHeight: Binding<CGFloat>, @ViewBuilder content: () -> Content) {
        _measuredHeight = measuredHeight
        self.content = content()
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.scrollerStyle = .overlay
        scrollView.autohidesScrollers = true
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder

        let host = HeightReportingHostingView(rootView: content)
        host.translatesAutoresizingMaskIntoConstraints = false
        scrollView.documentView = host

        let clipView = scrollView.contentView
        NSLayoutConstraint.activate([
            host.topAnchor.constraint(equalTo: clipView.topAnchor),
            host.leadingAnchor.constraint(equalTo: clipView.leadingAnchor),
            host.trailingAnchor.constraint(equalTo: clipView.trailingAnchor),
            host.widthAnchor.constraint(equalTo: clipView.widthAnchor),
        ])

        context.coordinator.host = host
        installHeightReporter(on: host)
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        scrollView.scrollerStyle = .overlay
        guard let host = context.coordinator.host else { return }
        host.rootView = content
        installHeightReporter(on: host)
        reportHeight(from: host)
    }

    private func installHeightReporter(on host: HeightReportingHostingView<Content>) {
        let binding = $measuredHeight
        host.onLayout = { [weak host] in
            guard let host else { return }
            let height = host.fittingSize.height
            guard height > 1, abs(height - binding.wrappedValue) > 0.5 else { return }
            DispatchQueue.main.async {
                binding.wrappedValue = height
            }
        }
    }

    private func reportHeight(from host: HeightReportingHostingView<Content>) {
        let height = host.fittingSize.height
        guard height > 1, abs(height - measuredHeight) > 0.5 else { return }
        DispatchQueue.main.async {
            measuredHeight = height
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    final class Coordinator {
        var host: HeightReportingHostingView<Content>?
    }
}

final class HeightReportingHostingView<Content: View>: NSHostingView<Content> {
    var onLayout: (() -> Void)?

    required init(rootView: Content) {
        super.init(rootView: rootView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layout() {
        super.layout()
        onLayout?()
    }
}
