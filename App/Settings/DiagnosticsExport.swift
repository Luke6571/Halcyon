import AppKit
import CleanUpFeature
import ImageIO
import LibraryKit
import UniformTypeIdentifiers

/// Writes the last analysis as `report.csv` plus small JPEG thumbnails named by row index,
/// into a new folder inside a folder the user picks. Nothing is sent anywhere.
@MainActor
enum DiagnosticsExport {
    static func run(model: CleanUpModel, library: any PhotoLibrary, allowNetwork: Bool,
                    progress: @escaping @MainActor (Int, Int) -> Void) async throws -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Export Here"
        panel.message = "Choose where to save the Halcyon diagnostics folder."
        guard panel.runModal() == .OK, let parent = panel.url else { return nil }

        let rows = model.diagnosticsRows()
        let stamp = Date().formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            .replacingOccurrences(of: ":", with: "-")
        let folder = parent.appendingPathComponent("Halcyon diagnostics \(stamp)", isDirectory: true)
        let thumbs = folder.appendingPathComponent("thumbs", isDirectory: true)
        try FileManager.default.createDirectory(at: thumbs, withIntermediateDirectories: true)
        try CleanUpModel.diagnosticsCSV(rows).write(to: folder.appendingPathComponent("report.csv"),
                                                    atomically: true, encoding: .utf8)
        for (i, row) in rows.enumerated() {
            try Task.checkCancellation()
            progress(i + 1, rows.count)
            guard let image = try? await library.thumbnail(for: row.asset.id, maxPixel: 384, allowNetwork: allowNetwork)
            else { continue }
            let url = thumbs.appendingPathComponent(String(format: "%04d.jpg", row.index))
            if let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
                CGImageDestinationFinalize(dest)
            }
        }
        return folder
    }
}
