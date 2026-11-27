import AppKit

struct WindowActivationRetention {
    private(set) var count = 0

    mutating func retain() -> Bool {
        count += 1
        return count == 1
    }

    mutating func release() -> Bool {
        guard count > 0 else { return false }
        count -= 1
        return count == 0
    }
}

/// Dhikr is normally accessory-only: no Dock icon and no Command-Tab entry.
/// While a user-facing window is open it becomes regular, then returns to the
/// accessory policy when the last retention is released.
@MainActor
enum WindowActivationPolicy {
    private static var retention = WindowActivationRetention()
    private static var promoted = false

    static func retain() {
        _ = retention.retain()
        guard !promoted, NSApp.activationPolicy() != .regular else { return }
        promoted = NSApp.setActivationPolicy(.regular)
    }

    static func release() {
        guard retention.release(), promoted else { return }
        if NSApp.setActivationPolicy(.accessory) {
            promoted = false
        }
    }
}
