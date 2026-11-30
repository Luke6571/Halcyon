import Foundation
import AnalysisKit
import LibraryKit

public enum ClutterClassifier {
    private typealias T = QualityThresholds

    /// nil = not clutter. Favourites are never clutter.
    public static func classify(
        _ info: AssetInfo, _ q: QualitySignals?
    ) -> (kind: ClutterKind, reason: String, startsTicked: Bool)? {
        if info.isFavorite { return nil }
        if info.isScreenshot { return (.screenshot, "Screenshot", false) }
        guard let q else { return nil }
        if q.meanLuma < T.darkMeanLuma && q.darkFraction >= T.darkFraction,
           q.brightFraction < T.darkMaxBrightFraction {
            return (.dark, "Almost completely black", true)
        }
        if let a = q.aesthetics, a < T.accidentalAesthetics, q.faceCount == 0, q.isUtility != true,
           q.sharpness < T.veryBlurrySharpness || q.meanLuma < T.accidentalMeanLuma {
            return (.accidental, "Looks like an accidental shot", true)
        }
        if q.sharpness < T.veryBlurrySharpness, let a = q.aesthetics, a < T.lowQualityAesthetics {
            return (.veryBlurry, "Very blurry", true)
        }
        if q.isUtility == true {
            return (.utility, "Looks like a utility photo (receipt, document, note)", false)
        }
        if q.sharpness < T.blurrySharpness { return (.blurry, "Blurry", false) }
        if let a = q.aesthetics, a < T.lowQualityAesthetics { return (.lowQuality, "Low quality", false) }
        return nil
    }

    public static func suggestions(
        for assets: [AssetInfo], quality: (String) -> QualitySignals?, excluding: Set<String>
    ) -> [Suggestion] {
        assets.compactMap { asset in
            guard !excluding.contains(asset.id),
                  let c = classify(asset, quality(asset.id)) else { return nil }
            let reason = asset.isInUserAlbum ? c.reason + " · in an album" : c.reason
            return Suggestion(
                id: asset.id, asset: asset, groupID: UUID(), keeperID: nil, reason: reason,
                startsTicked: c.startsTicked && !asset.isInUserAlbum, kind: .clutter(c.kind))
        }
    }
}
