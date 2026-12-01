import Foundation
import LibraryKit
import Recommender
import VideoKit

/// One analysed video as Halcyon currently sees it, for the diagnostics export.
public struct VideoDiagnosticsRow: Sendable {
    public let index: Int
    public let asset: AssetInfo
    /// "video:accidental" etc., or "-" when not suggested.
    public let kind: String
    public let reason: String
    public let ticked: Bool
    public let signals: VideoSignals?
    /// The video needed a look inside but Halcyon could not get one (no signals, or the sample did not complete).
    public let notCheckedInside: Bool
}

extension VideoCleanUpModel {
    static func videoKindName(_ kind: SuggestionKind) -> String {
        if case .video(let v) = kind { return "video:\(v.rawValue)" }
        return "other"
    }

    /// CSV with a header row; ids and reasons are quoted.
    public static func diagnosticsCSV(_ rows: [VideoDiagnosticsRow]) -> String {
        func q(_ s: String) -> String { "\"" + s.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
        func n(_ d: Double) -> String { String(format: "%.5f", d) }
        let df = ISO8601DateFormatter()
        var lines = ["index,id,created,duration,size,kind,reason,ticked,sampled,framesChecked,change,badFrameRatio,notCheckedInside"]
        for r in rows {
            let a = r.asset, s = r.signals
            let duration = a.duration ?? s?.duration
            lines.append([
                "\(r.index)", q(a.id), a.creationDate.map(df.string(from:)) ?? "",
                duration.map { String(format: "%.2f", $0) } ?? "", a.fileSize.map(String.init) ?? "",
                q(r.kind), q(r.reason), "\(r.ticked)",
                "\(s?.sampled ?? false)", "\(s?.frames.count ?? 0)",
                s.map { n($0.change) } ?? "", s.map { n($0.badFrameRatio) } ?? "",
                "\(r.notCheckedInside)",
            ].joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
