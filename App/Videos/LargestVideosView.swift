import SwiftUI
import LibraryKit
import VideoCleanUpFeature

/// Every video in the range, largest first, for deleting big ones by hand.
struct LargestVideosView: View {
    let library: any PhotoLibrary
    @Bindable var model: VideoCleanUpModel
    @State private var viewerID: String?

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
        .sheet(isPresented: Binding(get: { viewerID != nil }, set: { if !$0 { viewerID = nil } })) {
            LargestVideoViewer(library: library, model: model, currentID: $viewerID)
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
                .overlay { PlayButton(action: { viewerID = asset.id }, size: .title2) }
            VStack(alignment: .leading, spacing: 2) {
                Text(VideoFormat.size(asset.fileSize)).font(.headline)
                Text("\(VideoFormat.duration(asset.duration)) · "
                     + (asset.creationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Date unknown"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Play") { viewerID = asset.id }
                .help("Watch this video")
            if asset.isFavorite {
                Label("Favourite", systemImage: "heart.fill")
                    .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.secondary)
                    .help("Favourite: Halcyon won't delete it")
            }
        }
        .contentShape(Rectangle())
        .onTapGesture(count: 2) { viewerID = asset.id }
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

/// Plays videos from the Largest list one at a time. ←/→ move through the list, D ticks or unticks the shown
/// video for deletion, Space plays or pauses, Esc closes.
private struct LargestVideoViewer: View {
    let library: any PhotoLibrary
    let model: VideoCleanUpModel
    @Binding var currentID: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    @State private var playPauseToken = 0

    private var items: [AssetInfo] { model.largest }
    private var index: Int? { items.firstIndex { $0.id == currentID } }

    var body: some View {
        VStack(spacing: 0) {
            if let index {
                let asset = items[index]
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(VideoFormat.size(asset.fileSize)).font(.headline)
                        Text("· \(VideoFormat.duration(asset.duration)) · "
                             + (asset.creationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Date unknown"))
                            .foregroundStyle(.secondary)
                        Spacer()
                        if asset.isFavorite {
                            Label("Favourite", systemImage: "heart.fill").foregroundStyle(.secondary)
                        } else {
                            Toggle("Delete", isOn: Binding(get: { model.largestTicked.contains(asset.id) },
                                                           set: { _ in model.toggleLargest(asset.id) }))
                                .toggleStyle(.checkbox)
                        }
                    }
                    VideoPlayerPane(library: library, assetID: asset.id, playPauseToken: playPauseToken, autoplay: true)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .padding(20)
            }
            Divider()
            HStack {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled((index ?? 0) == 0)
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled((index ?? 0) >= items.count - 1)
                if let index { Text("\(index + 1) of \(items.count)").foregroundStyle(.secondary).monospacedDigit() }
                Spacer()
                Text("←→ next · D tick for deletion · Space play · Esc close")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.bar)
        }
        .frame(minWidth: 640, idealWidth: 900, minHeight: 480, idealHeight: 640)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onKeyPress(.space) { playPauseToken += 1; return .handled }
        .onKeyPress(characters: ["d", "D"]) { _ in
            if let index, !items[index].isFavorite { model.toggleLargest(items[index].id) }
            return .handled
        }
    }

    private func step(_ delta: Int) {
        guard let index, items.indices.contains(index + delta) else { return }
        currentID = items[index + delta].id
    }
}
