import AppKit
import Sparkle

/// The single owner of the Sparkle updater. Both the status-item menu and the
/// Settings → About section must drive the SAME updater instance — Sparkle
/// allows exactly one per app.
@MainActor
final class UpdateService {
    static let shared = UpdateService()

    let controller = SPUStandardUpdaterController(
        startingUpdater: true, updaterDelegate: nil, userDriverDelegate: nil
    )

    private init() {}

    var automaticallyChecksForUpdates: Bool {
        get { controller.updater.automaticallyChecksForUpdates }
        set { controller.updater.automaticallyChecksForUpdates = newValue }
    }

    func checkForUpdates() {
        controller.checkForUpdates(nil)
    }

    /// "0.2.2 (61)" — marketing version plus the monotonic build number Sparkle
    /// actually compares, so bug reports can quote both.
    var versionLine: String {
        let short = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?"
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
        return "\(short) (\(build))"
    }
}
