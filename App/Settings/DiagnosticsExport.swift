import AppKit
import CleanUpFeature
import ImageIO
import LibraryKit
import UniformTypeIdentifiers
import VideoCleanUpFeature

/// Writes the last analysis as `report.csv` plus small JPEG thumbnails named by row index (and, when videos were
/// analysed, `videos.csv` plus poster thumbnails in `video-thumbs`), and `timings.txt` (how long each phase took),
/// into a new folder inside a folder the user picks. Nothing is sent anywhere.
@MainActor
enum DiagnosticsExport {
    static func run(model: CleanUpModel, videos: VideoCleanUpModel, library: any PhotoLibrary, allowNetwork: Bool,
                    progress: @escaping @MainActor (Int, Int) -> Void) async throws -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose where to save the Halcyon diagnostics folder."
        guard panel.runModal() == .OK, let parent = panel.url else { return nil }

        let rows = model.state == .results ? model.diagnosticsRows() : []
        let videoRows = videos.state == .results ? videos.diagnosticsRows() : []
        let total = rows.count + videoRows.count
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let folder = parent.appendingPathComponent("Halcyon diagnostics \(stamp)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let timings = PhaseTiming.report(photos: rows.isEmpty ? [] : model.lastTimings,
                                         videos: videoRows.isEmpty ? [] : videos.lastTimings)
        if !timings.isEmpty {
            try timings.write(to: folder.appendingPathComponent("timings.txt"), atomically: true, encoding: .utf8)
        }
        var done = 0
        if !rows.isEmpty {
            let thumbs = folder.appendingPathComponent("thumbs", isDirectory: true)
            try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
            try CleanUpModel.diagnosticsCSV(rows).write(to: folder.appendingPathComponent("report.csv"),
                                                        atomically: true, encoding: .utf8)
            for row in rows {
                try Task.checkCancellation()
                done += 1
                progress(done, total)
                await writeThumb(row.asset.id, to: thumbs.appendingPathComponent(String(format: "%04d.jpg", row.index)),
                                 library: library, allowNetwork: allowNetwork)
            }
        }
        if !videoRows.isEmpty {
            let thumbs = folder.appendingPathComponent("video-thumbs", isDirectory: true)
            try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
            try VideoCleanUpModel.diagnosticsCSV(videoRows).write(to: folder.appendingPathComponent("videos.csv"),
                                                                  atomically: true, encoding: .utf8)
            for row in videoRows {
                try Task.checkCancellation()
                done += 1
                progress(done, total)
                await writeThumb(row.asset.id, to: thumbs.appendingPathComponent(String(format: "%04d.jpg", row.index)),
                                 library: library, allowNetwork: allowNetwork)
            }
        }
        return folder
    }

    private static func writeThumb(_ id: String, to url: URL, library: any PhotoLibrary, allowNetwork: Bool) async {
        guard let image = try? await library.thumbnail(for: id, maxPixel: 384, allowNetwork: allowNetwork) else { return }
        if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
            CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            CGImageDestinationFinalize(dest)
        }
    }
}
