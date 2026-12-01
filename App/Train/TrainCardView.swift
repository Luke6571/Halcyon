import SwiftUI
import LibraryKit

/// One photo at preview size: quick thumbnail first, then the sharp copy, with its date underneath.
struct TrainPhoto: View {
    let library: any PhotoLibrary
    let asset: AssetInfo
    var highlighted = false
    @State private var image: CGImage?
    @AppStorage("downloadPreviews") private var downloadPreviews = true

    var body: some View {
        VStack(spacing: 10) {
            ZStack {
                Rectangle().fill(.quaternary)
                if let image {
                    Image(decorative: image, scale: 1).resizable().scaledToFit()
                } else {
                    ProgressView()
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor, lineWidth: highlighted ? 4 : 0)
            }
            .shadow(color: .black.opacity(0.15), radius: 10, y: 4)
            Text(asset.creationDate?.formatted(date: .long, time: .shortened) ?? "Date unknown")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task(id: asset.id) {
            image = nil
            if let quick = (try? await library.thumbnail(for: asset.id, maxPixel: 1400, allowNetwork: false)) ?? nil { image = quick }
            guard !Task.isCancelled else { return }
            if let sharp = (try? await library.sharpPreview(for: asset.id, maxPixel: 1400, allowNetwork: downloadPreviews)) ?? nil { image = sharp }
        }
        .accessibilityElement(children: .combine)
    }
}
