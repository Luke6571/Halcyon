import SwiftUI
import LibraryKit
import TrainFeature

/// Review of the photos marked for removal in Train; ticked photos are deleted.
struct MarkedReviewSheet: View {
    let library: any PhotoLibrary
    let model: TrainModel
    @Environment(\.dismiss) private var dismiss
    @State private var items: [AssetInfo] = []
    @State private var ticked: Set<String> = []
    @State private var loaded = false

    private static let side: CGFloat = 140

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Marked for removal")
                    .font(.system(.title2, design: .rounded, weight: .semibold))
                Text("Ticked photos are deleted when you press Delete. Release a photo to keep it and take it off this list.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            Group {
                if !loaded {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                } else if items.isEmpty {
                    ContentUnavailableView("Nothing marked", systemImage: "checkmark.circle")
                } else {
                    ScrollView {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: Self.side), spacing: 14, alignment: .top)], spacing: 14) {
                            ForEach(items) { a in cell(a) }
                        }
                        .padding(.horizontal, 20).padding(.bottom, 20)
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text("Click a photo to tick or untick it. Photos in an album start unticked.")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Release \(ticked.count == items.count ? "all" : "\(ticked.count)")") {
                    release(items.map(\.id).filter(ticked.contains))
                }
                .disabled(ticked.isEmpty)
                .help("Keep the ticked photos and take them off the marked list")
                Button("Close") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(role: .destructive) {
                    let ids = items.map(\.id).filter(ticked.contains)
                    dismiss()
                    Task { await model.deleteMarked(ids) }
                } label: { Text("Delete \(ticked.count)") }
                .buttonStyle(.borderedProminent).tint(.red)
                .disabled(ticked.isEmpty)
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .background(.bar)
        }
        .frame(minWidth: 640, idealWidth: 760, minHeight: 460, idealHeight: 560)
        .task {
            items = await model.markedItems()
            ticked = Set(items.filter { !$0.isInUserAlbum }.map(\.id))
            loaded = true
        }
    }

    private func cell(_ a: AssetInfo) -> some View {
        let on = ticked.contains(a.id)
        return VStack(alignment: .leading, spacing: 4) {
            MarkedThumbnail(library: library, assetID: a.id)
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(on ? Color.red.opacity(0.7) : .clear, lineWidth: 3)
                }
                .overlay(alignment: .topLeading) {
                    Image(systemName: on ? "checkmark.circle.fill" : "circle")
                        .font(.title2)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, on ? Color.red : Color.black.opacity(0.45))
                        .shadow(radius: 2)
                        .padding(8)
                }
            HStack(spacing: 4) {
                Text(a.isInUserAlbum ? "In an album" : (a.creationDate?.formatted(date: .abbreviated, time: .omitted) ?? " "))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer(minLength: 0)
                Button { release([a.id]) } label: {
                    Label("Release", systemImage: "arrow.uturn.backward")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.borderless)
                .help("Keep this photo and take it off the marked list")
            }
            .frame(width: Self.side)
        }
        .contentShape(Rectangle())
        .onTapGesture { if on { ticked.remove(a.id) } else { ticked.insert(a.id) } }
        .contextMenu {
            Button("Release") { release([a.id]) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    /// Unmarks the photos (each records a "keep" answer) and removes them from the sheet.
    private func release(_ ids: [String]) {
        let set = Set(ids)
        withAnimation(.snappy) {
            for id in ids { model.unmark(id) }
            items.removeAll { set.contains($0.id) }
            ticked.subtract(set)
        }
    }
}

private struct MarkedThumbnail: View {
    let library: any PhotoLibrary
    let assetID: String
    @State private var image: CGImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image { Image(decorative: image, scale: 2).resizable().scaledToFill() }
        }
        .task(id: assetID) {
            image = (try? await library.thumbnail(for: assetID, maxPixel: 280, allowNetwork: false)) ?? nil
        }
    }
}
