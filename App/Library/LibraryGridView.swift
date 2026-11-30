import SwiftUI
import LibraryKit

struct LibraryGridView: View {
    let library: any PhotoLibrary

    @State private var status: AuthStatus = .notDetermined
    @State private var assets: [AssetInfo] = []
    @State private var loadFailed = false

    private let columns = [GridItem(.adaptive(minimum: 160, maximum: 160), spacing: 8)]

    var body: some View {
        Group {
            switch status {
            case .authorized:
                grid
            case .limited, .denied:
                PhotoAccessView()
            case .notDetermined:
                ProgressView()
            }
        }
        .task {
            var current = library.authorizationStatus()
            if current == .notDetermined { current = await library.requestAuthorization() }
            status = current == .notDetermined ? .denied : current
            guard status == .authorized else { return }
            await load()
        }
    }

    private var grid: some View {
        ScrollView {
            if loadFailed {
                Text("Couldn't load your library.").foregroundStyle(.secondary).padding()
            } else if assets.isEmpty {
                Text("No photos in the last 30 days.").foregroundStyle(.secondary).padding()
            }
            LazyVGrid(columns: columns, spacing: 8) {
                ForEach(assets) { asset in
                    ThumbnailCell(library: library, id: asset.id)
                }
            }
            .padding()
        }
    }

    private func load() async {
        let end = Date()
        let start = Calendar.current.date(byAdding: .day, value: -30, to: end) ?? end
        do {
            let found = try await library.assets(in: DateRange(start: start, end: end), mediaTypes: [.image])
            assets = found.reversed() // newest first
        } catch {
            loadFailed = true
        }
    }
}

private struct ThumbnailCell: View {
    let library: any PhotoLibrary
    let id: String
    @State private var image: CGImage?
    @AppStorage("downloadPreviews") private var downloadPreviews = true

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 2)
                    .resizable()
                    .scaledToFill()
            } else {
                Image(systemName: "icloud").foregroundStyle(.secondary)
            }
        }
        .frame(width: 160, height: 160)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .task(id: id) {
            if let quick = (try? await library.thumbnail(for: id, maxPixel: 320, allowNetwork: false)) ?? nil { image = quick }
            guard !Task.isCancelled else { return }
            if let sharp = (try? await library.sharpPreview(for: id, maxPixel: 320, allowNetwork: downloadPreviews)) ?? nil { image = sharp }
        }
    }
}
