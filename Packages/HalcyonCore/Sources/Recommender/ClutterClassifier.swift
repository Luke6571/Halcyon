import Foundation
import AnalysisKit
import LibraryKit

public enum ClutterClassifier {
    private typealias T = QualityThresholds

    /// nil = not clutter. Favourites are never clutter.
    public static func classify(
        _ info: AssetInfo, _ q: QualitySignals?, semantic: SemanticMatch? = nil
    ) -> (kind: ClutterKind, reason: String, startsTicked: Bool)? {
        if info.isFavorite { return nil }
        if info.isScreenshot { return (.screenshot, "Screenshot", false) }
        guard let q else { return nil }
        let oldDark = T.isDark(q)
        let semanticDark = (semantic?.blackProbability ?? 0) >= T.blackProbability && q.meanLuma < T.blackMeanLuma
            && q.faceCount == 0 && q.brightFraction < T.blackMaxBrightFraction
        if oldDark || semanticDark {
            return (.dark, "Almost completely black", true)
        }
        if let a = q.aesthetics, a < T.accidentalAesthetics, q.faceCount == 0, q.isUtility != true,
           q.sharpness < T.veryBlurrySharpness || q.meanLuma < T.accidentalMeanLuma {
            return (.accidental, "Looks like an accidental shot", true)
        }
        if q.sharpness < T.veryBlurrySharpness, let a = q.aesthetics, a < T.lowQualityAesthetics {
            return (.veryBlurry, "Very blurry", true)
        }
        if let m = semantic, let hit = semanticClutter(m, q) { return hit }
        if q.isUtility == true {
            return (.utility, "Looks like a utility photo (receipt, document, note)", false)
        }
        if q.sharpness < T.blurrySharpness {
            let ticked = q.faceCount == 0 && (q.aesthetics.map { $0 <= T.blurryTickAesthetics } ?? false)
            return (.blurry, "Blurry", ticked)
        }
        if let a = q.aesthetics, a < T.lowQualityAesthetics {
            return (.lowQuality, "Low quality", a <= T.lowQualityTickAesthetics && q.faceCount == 0)
        }
        return nil
    }

    private static func semanticClutter(
        _ m: SemanticMatch, _ q: QualitySignals
    ) -> (kind: ClutterKind, reason: String, startsTicked: Bool)? {
        guard let cat = m.category, m.probability >= T.semanticMaybe else { return nil }
        let p = m.probability
        switch cat {
        case .screen:
            return (.screen, "Photo of a screen", p >= T.screenTick && q.faceCount == 0)
        case .plainSurface:
            let ticked = p >= T.plainSurfaceTick && q.faceCount == 0
                && (q.aesthetics.map { $0 < T.plainSurfaceTickAesthetics } ?? false)
            return (.plainSurface, "Plain surface", ticked)
        case .food:
            guard let a = q.aesthetics, a < T.foodMaxAesthetics else { return nil }
            return (.food, "Food photo", a < T.foodTickAesthetics && q.faceCount == 0)
        case .scenery:
            guard let a = q.aesthetics, a < T.sceneryMaxAesthetics else { return nil }
            return (.scenery, "Scenery shot", a <= T.sceneryTickAesthetics && q.faceCount == 0)
        case .receipt: return (.receipt, "Receipt", false)
        case .document: return (.document, "Document", false)
        case .note: return (.note, "Whiteboard or handwritten note", false)
        case .ticketSign: return (.ticketSign, "Ticket or sign", false)
        case .savedImage:
            return (.savedImage, "Saved image (wallpaper, meme, graphic)", p >= T.savedImageTick && q.faceCount == 0)
        case .black, .normal: return nil
        }
    }

    public static func suggestions(
        for assets: [AssetInfo], quality: (String) -> QualitySignals?,
        semantic: (String) -> SemanticMatch? = { _ in nil }, excluding: Set<String>
    ) -> [Suggestion] {
        assets.compactMap { asset in
            guard !excluding.contains(asset.id),
                  let c = classify(asset, quality(asset.id), semantic: semantic(asset.id)) else { return nil }
            let reason = asset.isInUserAlbum ? c.reason + " · in an album" : c.reason
            return Suggestion(
                id: asset.id, asset: asset, groupID: UUID(), keeperID: nil, reason: reason,
                startsTicked: c.startsTicked && !asset.isInUserAlbum, kind: .clutter(c.kind))
        }
    }
}
