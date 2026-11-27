import Combine
import Foundation

enum MainWindowSection: String, CaseIterable, Identifiable, Sendable {
    case history
    case routines
    case adhkar
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .history: "History"
        case .routines: "Routines"
        case .adhkar: "Adhkar"
        case .settings: "Settings"
        }
    }


    var systemImage: String {
        switch self {
        case .history: "calendar"
        case .routines: "list.bullet.rectangle"
        case .adhkar: "books.vertical"
        case .settings: "gearshape"
        }
    }
}

struct DiscoveryDraft: Equatable, Sendable {
    let discoveredId: String?
    let arabic: String
}

/// Shared routing and visibility state for the unified window. Keeping this as
/// a small model lets menu actions, popover buttons, and the SwiftUI sidebar all
/// drive the same selection instead of duplicating window state.
@MainActor
final class MainWindowModel: ObservableObject {
    @Published var selectedSection: MainWindowSection = .history
    @Published var isVisible = false
    @Published var pendingDiscoveryDraft: DiscoveryDraft?
}
