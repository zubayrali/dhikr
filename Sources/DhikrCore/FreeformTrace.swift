import Foundation

/// Diagnostic tracing for free-form boundary-accounting analysis.
/// Enable with PIPELINE_TRACE=1. Zero cost when disabled — the message
/// autoclosure is never evaluated unless tracing is on.
public enum FreeformTrace {
    public static let enabled: Bool = ProcessInfo.processInfo.environment["PIPELINE_TRACE"] == "1"

    public static func log(_ message: @autoclosure () -> String) {
        guard enabled else { return }
        print("TRACE \(message())")
    }
}
