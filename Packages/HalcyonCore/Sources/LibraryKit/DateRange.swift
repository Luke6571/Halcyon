import Foundation

/// Half-open date range [start, end).
public struct DateRange: Sendable, Hashable {
    public let start: Date
    public let end: Date

    public init(start: Date, end: Date) {
        self.start = start
        self.end = end
    }

    public func contains(_ d: Date) -> Bool { d >= start && d < end }
}
