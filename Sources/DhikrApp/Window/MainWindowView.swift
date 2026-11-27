import AppKit
import SwiftUI
import DhikrCore

struct MainWindowView: View {
    @ObservedObject var controller: SessionController
    @ObservedObject var model: MainWindowModel
    let onSaveDiscovered: (String?, String) -> Void
    @State private var columnVisibility = NavigationSplitViewVisibility.all

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            List(selection: $model.selectedSection) {
                ForEach(MainWindowSection.allCases) { section in
                    HStack(spacing: 9) {
                        Image(systemName: section.systemImage)
                            .foregroundStyle(model.selectedSection == section
                                ? AnyShapeStyle(.primary)
                                : AnyShapeStyle(.tint))
                            .frame(width: 18)
                        Text(section.title)
                    }
                    .tag(section)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 184, ideal: 204, max: 232)
        } detail: {
            GeometryReader { geometry in
                detail
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .top)
            }
            .navigationTitle(model.selectedSection.title)
        }
        .navigationSplitViewStyle(.balanced)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Button(action: toggleSidebar) {
                    Label(sidebarToggleTitle, systemImage: "sidebar.left")
                }
                .keyboardShortcut("s", modifiers: [.control, .command])
                .help(sidebarToggleTitle)
            }
        }
    }

    private var sidebarShown: Bool {
        columnVisibility != .detailOnly
    }

    private var sidebarToggleTitle: String {
        sidebarShown ? "Hide Sidebar" : "Show Sidebar"
    }

    private func toggleSidebar() {
        let next: NavigationSplitViewVisibility = sidebarShown ? .detailOnly : .all
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            columnVisibility = next
        } else {
            withAnimation { columnVisibility = next }
        }
    }

    @ViewBuilder
    private var detail: some View {
        switch model.selectedSection {
        case .history:
            HistoryView(controller: controller, onSaveDiscovered: onSaveDiscovered)
        case .routines:
            RoutinesView(controller: controller)
        case .adhkar:
            AdhkarView(controller: controller, model: model)
        case .settings:
            SettingsPageView(controller: controller)
        }
    }
}

extension View {
    @ViewBuilder
    func dhikrSoftTopScrollEdge() -> some View {
        if #available(macOS 26.0, *) {
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}
