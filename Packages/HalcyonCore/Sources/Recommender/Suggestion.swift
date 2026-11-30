import Foundation
import LibraryKit

public struct Suggestion: Sendable, Hashable, Identifiable {
    /// Asset id.
    public let id: String
    public let asset: AssetInfo
    public let groupID: UUID
    public let keeperID: String
    public let reason: String
    public let startsTicked: Bool
    /// True when this is a byte-identical copy of its keeper (not just visually similar).
    public let isExactDuplicate: Bool

    public init(id: String, asset: AssetInfo, groupID: UUID, keeperID: String, reason: String, startsTicked: Bool,
                isExactDuplicate: Bool = false) {
        self.id = id
        self.asset = asset
        self.groupID = groupID
        self.keeperID = keeperID
        self.reason = reason
        self.startsTicked = startsTicked
        self.isExactDuplicate = isExactDuplicate
    }
}
