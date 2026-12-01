import Foundation
import AnalysisKit
import LibraryKit
import Recommender

/// One analysed photo as Halcyon currently sees it, for the diagnostics export.
public struct DiagnosticsRow: Sendable {
    public let index: Int
    public let asset: AssetInfo
    /// "To Delete", "Maybe", "Kept" or "-" when not suggested.
    public let tab: String
    public let kind: String
    public let reason: String
    public let keeperID: String?
    public let quality: QualitySignals?
    public let learnedRemove: Double?
    public let hasEmbedding: Bool
    public let semantic: SemanticMatch?
}

extension CleanUpModel {
    /// Every analysed photo of the last run, in date order, with its current placement and scores.
    public func diagnosticsRows() -> [DiagnosticsRow] {
        let byID = Dictionary(suggestions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let toDelete = Set(toDeleteItems.map(\.id)), kept = Set(keptItems.map(\.id))
        let assets = analyzedAssets.sorted { ($0.creationDate ?? .distantPast) < ($1.creationDate ?? .distantPast) }
        return assets.enumerated().map { i, a in
            let s = byID[a.id]
            let tab = s == nil ? "-" : toDelete.contains(a.id) ? "To Delete" : kept.contains(a.id) ? "Kept" : "Maybe"
            return DiagnosticsRow(
                index: i + 1, asset: a, tab: tab,
                kind: s.map { Self.kindName($0.kind) } ?? "-",
                reason: s?.reason ?? "", keeperID: s?.keeperID,
                quality: quality(for: a.id), learnedRemove: learnedScore(for: a.id),
                hasEmbedding: hasFeatures(a.id), semantic: semanticMatch(for: a.id))
        }
    }

    static func kindName(_ kind: SuggestionKind) -> String {
        switch kind {
        case .exactDuplicate: "exactDuplicate"
        case .nearDuplicate: "nearDuplicate"
        case .clutter(let c): "clutter:\(c.rawValue)"
        case .learned: "learned"
        case .video(let v): "video:\(v.rawValue)"
        }
    }

    /// CSV with a header row; ids and reasons are quoted.
    public static func diagnosticsCSV(_ rows: [DiagnosticsRow]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func n(_ d: Double?) -> String { d.map { String(format: "%.5f", $0) } ?? "" }
        let df = ISO8601DateFormatter()
        var lines = ["index,date,tab,kind,reason,favourite,album,screenshot,edited,width,height,fileSize,"
            + "sharpness,meanLuma,darkFraction,brightFraction,aesthetics,isUtility,faces,faceQuality,eyesClosed,"
            + "learnedRemove,hasEmbedding,"
            + "semanticCategory,semanticProbability,blackProbability,keeperID,assetID"]
        for r in rows {
            let a = r.asset, qs = r.quality
            lines.append([
                "\(r.index)", a.creationDate.map(df.string(from:)) ?? "", q(r.tab), q(r.kind), q(r.reason),
                "\(a.isFavorite)", "\(a.isInUserAlbum)", "\(a.isScreenshot)", "\(a.hasAdjustments)",
                "\(a.pixelWidth)", "\(a.pixelHeight)", a.fileSize.map(String.init) ?? "",
                n(qs?.sharpness), n(qs?.meanLuma), n(qs?.darkFraction), n(qs?.brightFraction), n(qs?.aesthetics),
                qs?.isUtility.map { "\($0)" } ?? "", qs.map { "\($0.faceCount)" } ?? "", n(qs?.faceQuality),
                qs.map { "\($0.eyesClosedCount)" } ?? "",
                n(r.learnedRemove), "\(r.hasEmbedding)",
                r.semantic?.category?.rawValue ?? "", n(r.semantic?.probability), n(r.semantic?.blackProbability),
                q(r.keeperID ?? ""), q(a.id),
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
