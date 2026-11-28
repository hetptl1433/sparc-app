import Foundation

/// Debug-only timings, printed when SPARC is launched with `--sparc-timing` (e.g. by
/// `xcrun devicectl device process launch --console … --sparc-timing`). Release builds compile none of it.
enum SPARCTiming {
    #if DEBUG
    static let enabled = ProcessInfo.processInfo.arguments.contains("--sparc-timing")
    static func log(_ label: String, since start: TimeInterval) {
        guard enabled else { return }
        let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
        print("SPARC-TIMING \(label) \(ms)ms")
    }
    static var now: TimeInterval { ProcessInfo.processInfo.systemUptime }
    #endif
}
