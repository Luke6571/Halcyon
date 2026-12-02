import Foundation

/// How long one phase of an analysis run took.
public struct PhaseTiming: Sendable, Equatable {
    public let name: String
    public let seconds: Double

    public init(name: String, seconds: Double) {
        self.name = name
        self.seconds = seconds
    }

    /// Plain-text report for the diagnostics export; a section appears only when that analysis ran.
    public static func report(photos: [PhaseTiming], videos: [PhaseTiming]) -> String {
        var out = ""
        for (title, timings) in [("Photos", photos), ("Videos", videos)] where !timings.isEmpty {
            out += "\(title)\n"
            for t in timings { out += "  \(t.name) \(String(format: "%.2f", t.seconds)) s\n" }
        }
        return out
    }
}

/// Measures consecutive phases: each `lap` closes the phase started by the previous one.
public struct PhaseClock: Sendable {
    private let clock = ContinuousClock()
    private var start: ContinuousClock.Instant
    public private(set) var timings: [PhaseTiming] = []

    public init() { start = clock.now }

    public mutating func lap(_ name: String) {
        let now = clock.now
        let d = now - start
        timings.append(PhaseTiming(name: name, seconds: Double(d.components.seconds) + Double(d.components.attoseconds) / 1e18))
        start = now
    }
}
