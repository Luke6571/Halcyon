import Foundation
import LibraryKit

public enum ClutterKind: String, Sendable, Hashable, CaseIterable {
    case dark, accidental, veryBlurry, screenshot, utility, blurry, lowQuality
    case screen, receipt, document, note, ticketSign, savedImage, food, plainSurface, scenery
}

public enum VideoKind: String, Sendable, Hashable, CaseIterable {
    case exactDuplicate, accidental, screenRecording, take, longBoring
    case likelyTake, veryShort, poorPoster
}

public enum SuggestionKind: Sendable, Hashable {
    case exactDuplicate, nearDuplicate, clutter(ClutterKind), learned, video(VideoKind)
}

public struct Suggestion: Sendable, Hashable, Identifiable {
    /// Asset id.
    public let id: String
    public let asset: AssetInfo
    public let groupID: UUID
    /// The copy being kept; nil for clutter suggestions, which have no kept copy.
    public let keeperID: String?
    public let reason: String
    public let startsTicked: Bool
    public let kind: SuggestionKind

    /// True when this is a byte-identical copy of its keeper (not just visually similar).
    public var isExactDuplicate: Bool { kind == .exactDuplicate }

    public init(id: String, asset: AssetInfo, groupID: UUID, keeperID: String?, reason: String, startsTicked: Bool,
                kind: SuggestionKind) {
        self.id = id
        self.asset = asset
        self.groupID = groupID
        self.keeperID = keeperID
        self.reason = reason
        self.startsTicked = startsTicked
        self.kind = kind
    }
}
