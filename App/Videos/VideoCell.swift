import SwiftUI
import LibraryKit
import Recommender
import VideoKit

enum VideoFormat {
    /// "0:03", "12:40", "1:02:05".
    static func duration(_ seconds: TimeInterval?) -> String {
        guard let seconds, seconds.isFinite, seconds >= 0 else { return "–:––" }
        let total = Int(seconds.rounded())
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }

    static func size(_ bytes: Int64?) -> String {
        bytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Size unknown"
    }
}

/// Poster frame of a video, loaded like the photo thumbnails.
struct VideoPoster: View {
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
                Image(systemName: "video").foregroundStyle(.secondary)
            }
        }
        .task(id: assetID) {
            if let quick = (try? await library.thumbnail(for: assetID, maxPixel: maxPixel, allowNetwork: false)) ?? nil { image = quick }
            guard !Task.isCancelled, image == nil else { return }
            if let sharp = (try? await library.thumbnail(for: assetID, maxPixel: maxPixel, allowNetwork: downloadPreviews)) ?? nil { image = sharp }
        }
    }
}

/// Tile for one video suggestion: poster, duration and size badges, an inset of the copy being kept, and the reason.
struct VideoCell: View {
    let library: any PhotoLibrary
    let suggestion: Suggestion
    let keeper: AssetInfo?
    let ticked: Bool
    var kept = false
    var selected = false
    var onSelect: () -> Void = {}
    var onOpen: () -> Void = {}
    var onToggle: () -> Void = {}

    static let side: CGFloat = 160
    private static let inset: CGFloat = 44

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            VideoPoster(library: library, assetID: suggestion.id, maxPixel: 320)
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) { badge }
                .overlay(alignment: .bottomTrailing) { keeperInset }
                .overlay(alignment: .bottomLeading) { durationBadge }
                .overlay(alignment: .topTrailing) { kindBadge }
                .overlay { PlayButton(action: onOpen) }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(selected ? Color.accentColor : (ticked ? Color.red.opacity(0.7) : .clear), lineWidth: 3)
                }
            Text(suggestion.reason)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: Self.side, alignment: .leading)
            Text(VideoFormat.size(suggestion.asset.fileSize))
                .font(.caption2)
                .foregroundStyle(.tertiary)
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

    private var durationBadge: some View {
        Text(VideoFormat.duration(suggestion.asset.duration))
            .font(.caption.weight(.semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(.black.opacity(0.55), in: Capsule())
            .padding(8)
    }

    private var kindSymbol: (name: String, label: String)? {
        guard case .video(let kind) = suggestion.kind else { return nil }
        switch kind {
        case .exactDuplicate: return ("square.on.square", "Exact duplicate")
        case .accidental: return ("hand.raised", "Accidental clip")
        case .take: return ("film.stack", "Repeated take")
        case .screenRecording: return ("record.circle", "Screen recording")
        case .longBoring: return ("hourglass", "Long and uneventful")
        case .likelyTake: return ("film.stack", "Looks like another take")
        case .veryShort: return ("timer", "Very short clip")
        case .poorPoster: return ("moon.zzz", "Looks dark or blurry")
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
            VideoPoster(library: library, assetID: keeper.id, maxPixel: 96)
                .frame(width: Self.inset, height: Self.inset)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(.white, lineWidth: 2) }
                .shadow(radius: 2)
                .padding(6)
                .help("Keeping this video")
        }
    }
}

/// A round play button over a video poster; opens the player.
struct PlayButton: View {
    let action: () -> Void
    var size: Font = .largeTitle

    var body: some View {
        Button(action: action) {
            Image(systemName: "play.circle.fill")
                .font(size)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, Color.black.opacity(0.45))
                .shadow(radius: 3)
        }
        .buttonStyle(.plain)
        .help("Play")
        .accessibilityLabel("Play video")
    }
}
