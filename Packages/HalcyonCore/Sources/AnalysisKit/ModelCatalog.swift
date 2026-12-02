import Foundation

/// Finds the image models Halcyon can use: the bundled one first, then every valid manifest folder in the
/// user's Models folder (sorted by folder name). Nothing is downloaded.
public enum ModelCatalog {
    public static let manifestName = "manifest.json"

    /// `problems` holds one line per skipped folder, for the log.
    public static func discover(userFolder: URL, bundled: ModelEntry?) -> (entries: [ModelEntry], problems: [String]) {
        var entries = bundled.map { [$0] } ?? []
        var problems: [String] = []
        var seen = Set(entries.map(\.id))
        let fm = FileManager.default
        let folders = ((try? fm.contentsOfDirectory(at: userFolder, includingPropertiesForKeys: [.isDirectoryKey],
                                                     options: [.skipsHiddenFiles])) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        for folder in folders {
            let name = folder.lastPathComponent
            let manifest: EmbedderManifest
            do {
                let data = try Data(contentsOf: folder.appendingPathComponent(manifestName))
                manifest = try JSONDecoder().decode(EmbedderManifest.self, from: data)
            } catch {
                problems.append("\(name): manifest.json is missing or not valid")
                continue
            }
            guard manifest.dimension > 0 else {
                problems.append("\(name): dimension must be positive"); continue
            }
            guard !manifest.identifier.isEmpty, !manifest.input.isEmpty, !manifest.output.isEmpty else {
                problems.append("\(name): identifier, input and output must not be empty"); continue
            }
            guard isPlainName(manifest.model), manifest.model.hasSuffix(".mlmodelc") else {
                problems.append("\(name): model must be a compiled .mlmodelc in the same folder"); continue
            }
            let modelURL = folder.appendingPathComponent(manifest.model, isDirectory: true)
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: modelURL.path, isDirectory: &isDirectory), isDirectory.boolValue else {
                problems.append("\(name): \(manifest.model) not found"); continue
            }
            guard seen.insert(manifest.identifier).inserted else {
                problems.append("\(name): identifier \(manifest.identifier) is already used"); continue
            }
            entries.append(ModelEntry(id: manifest.identifier, displayName: manifest.displayName,
                                      modelURL: modelURL, manifest: manifest))
        }
        return (entries, problems)
    }

    /// The entry with `id`, else the first (the bundled model); nil only when there are none.
    public static func select(_ id: String?, in entries: [ModelEntry]) -> ModelEntry? {
        entries.first { $0.id == id } ?? entries.first
    }

    private static func isPlainName(_ s: String) -> Bool {
        !s.isEmpty && !s.contains("/") && !s.contains("\\") && s != "." && s != ".." && !s.hasPrefix(".")
    }
}
