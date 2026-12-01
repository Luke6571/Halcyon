import SwiftUI
import LibraryKit
import VideoCleanUpFeature

/// Every video in the range, largest first, for deleting big ones by hand.
struct LargestVideosView: View {
    let library: any PhotoLibrary
    @Bindable var model: VideoCleanUpModel

    var body: some View {
        VStack(spacing: 0) {
            if model.largest.isEmpty {
                Text("No videos in this range")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.largest) { asset in
                    row(asset)
                }
                .listStyle(.inset)
                .allowsHitTesting(model.state != .deleting)
            }
            Divider()
            bottomBar
        }
    }

    private func row(_ asset: AssetInfo) -> some View {
        let ticked = model.largestTicked.contains(asset.id)
        return HStack(spacing: 12) {
            Toggle("", isOn: Binding(get: { ticked }, set: { _ in model.toggleLargest(asset.id) }))
                .toggleStyle(.checkbox)
                .labelsHidden()
                .disabled(asset.isFavorite)
            VideoPoster(library: library, assetID: asset.id, maxPixel: 160)
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(VideoFormat.size(asset.fileSize)).font(.headline)
                Text("\(VideoFormat.duration(asset.duration)) · "
                     + (asset.creationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Date unknown"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if asset.isFavorite {
                Label("Favourite", systemImage: "heart.fill")
                    .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                    .help("Favourite: Halcyon won't delete it")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { if !asset.isFavorite { model.toggleLargest(asset.id) } }
        .accessibilityElement(children: .combine)
    }

    private var bottomBar: some View {
        let n = model.largestTicked.count
        let bytes = model.largest.filter { model.largestTicked.contains($0.id) }.reduce(Int64(0)) { $0 + ($1.fileSize ?? 0) }
        return HStack {
            Text("\(n) selected · \(ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))")
                .foregroundStyle(.secondary)
            Spacer()
            if model.state == .deleting { ProgressView().controlSize(.small) }
            Button(role: .destructive) { Task { await model.deleteLargestTicked() } } label: {
                Text("Delete \(n)")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(n == 0 || model.state == .deleting)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }
}
