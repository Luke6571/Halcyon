import SwiftUI
import LibraryKit
import Recommender

/// Tile for one suggestion: its thumbnail, an inset of the copy being kept, and the reason.
struct SuggestionCell: View {
    let library: any PhotoLibrary
    let suggestion: Suggestion
    let keeper: AssetInfo?
    let ticked: Bool
    var onToggle: () -> Void = {}

    static let side: CGFloat = 160
    private static let inset: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Thumbnail(library: library, assetID: suggestion.id, maxPixel: 320)
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) { badge }
                .overlay(alignment: .bottomTrailing) { keeperInset }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(ticked ? Color.red.opacity(0.7) : .clear, lineWidth: 2)
                }
            Text(suggestion.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: Self.side, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onToggle)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var badge: some View {
        Image(systemName: ticked ? "checkmark.circle.fill" : "plus.circle.fill")
            .font(.title2)
            .symbolRenderingMode(.palette)
            .foregroundStyle(.white, ticked ? Color.red : Color.black.opacity(0.45))
            .shadow(radius: 2)
            .padding(8)
    }

    @ViewBuilder private var keeperInset: some View {
        if let keeper {
            Thumbnail(library: library, assetID: keeper.id, maxPixel: 96)
                .frame(width: Self.inset, height: Self.inset)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white, lineWidth: 2) }
                .shadow(radius: 2)
                .padding(6)
                .help("Keeping this copy")
        }
    }
}

private struct Thumbnail: View {
    let library: any PhotoLibrary
    let assetID: String
    let maxPixel: Int
    @State private var image: CGImage?
    @AppStorage("downloadPreviews") private var downloadPreviews = true

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFill()
            } else {
                Image(systemName: "icloud").foregroundStyle(.secondary)
            }
        }
        .task(id: assetID) {
            image = (try? await library.thumbnail(for: assetID, maxPixel: maxPixel, allowNetwork: downloadPreviews)) ?? nil
        }
    }
}
