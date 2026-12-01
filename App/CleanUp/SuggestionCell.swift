import SwiftUI
import LibraryKit
import Recommender

/// Tile for one suggestion: its thumbnail, an inset of the copy being kept, and the reason.
struct SuggestionCell: View {
    let library: any PhotoLibrary
    let suggestion: Suggestion
    let keeper: AssetInfo?
    let ticked: Bool
    var kept = false
    var selected = false
    var onSelect: () -> Void = {}
    var onOpen: () -> Void = {}
    /// Moves the tile between tabs: ticks/unticks it, or un-keeps it in the Kept tab.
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
                .overlay(alignment: .topTrailing) { kindBadge }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : (ticked ? Color.red.opacity(0.7) : .clear), lineWidth: 3)
                }
            Text(suggestion.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: Self.side, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2, perform: onOpen)
        .onTapGesture(perform: onSelect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var badge: some View {
        Button(action: onToggle) {
            Image(systemName: kept ? "bookmark.circle.fill" : (ticked ? "checkmark.circle.fill" : "plus.circle.fill"))
                .font(.title2)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, kept ? Color.blue : (ticked ? Color.red : Color.black.opacity(0.45)))
                .shadow(radius: 2)
        }
        .buttonStyle(.plain)
        .padding(8)
        .help(kept ? "Kept. Click to move back to Maybe" : (ticked ? "Move to Maybe" : "Move to To Delete"))
    }

    private var kindSymbol: (name: String, label: String)? {
        switch suggestion.kind {
        case .exactDuplicate, .nearDuplicate: return nil
        case .video: return ("video", "Video")
        case .learned: return ("brain.head.profile", "Learned from your answers")
        case .clutter(let kind): return clutterSymbol(kind)
        }
    }

    private func clutterSymbol(_ kind: ClutterKind) -> (name: String, label: String) {
        switch kind {
        case .screenshot: return ("camera.viewfinder", "Screenshot")
        case .blurry, .veryBlurry: return ("drop", "Blurry")
        case .dark: return ("moon.fill", "Dark")
        case .accidental: return ("hand.raised", "Accidental shot")
        case .utility: return ("doc.text", "Utility photo")
        case .lowQuality: return ("wand.and.stars.inverse", "Low quality")
        case .screen: return ("ipad.landscape", "Photo of a screen")
        case .receipt: return ("receipt", "Receipt")
        case .document: return ("doc.text", "Document")
        case .note: return ("note.text", "Whiteboard or note")
        case .ticketSign: return ("signpost.right", "Ticket or sign")
        case .savedImage: return ("photo.artframe", "Saved image")
        case .food: return ("fork.knife", "Food photo")
        case .plainSurface: return ("square.dashed", "Plain surface")
        case .scenery: return ("mountain.2", "Scenery shot")
        }
    }

    @ViewBuilder private var kindBadge: some View {
        if let symbol = kindSymbol {
            Image(systemName: symbol.name)
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .padding(6)
                .background(.black.opacity(0.5), in: Circle())
                .shadow(radius: 2)
                .padding(8)
                .help(symbol.label)
                .accessibilityLabel(symbol.label)
        }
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
            if let quick = (try? await library.thumbnail(for: assetID, maxPixel: maxPixel, allowNetwork: false)) ?? nil { image = quick }
            guard !Task.isCancelled else { return }
            if let sharp = (try? await library.sharpPreview(for: assetID, maxPixel: maxPixel, allowNetwork: downloadPreviews)) ?? nil { image = sharp }
        }
    }
}
