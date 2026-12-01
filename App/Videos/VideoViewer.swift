import SwiftUI
@preconcurrency import AVFoundation
import Combine
import AVKit
import CleanUpFeature
import LibraryKit
import Recommender
import VideoCleanUpFeature
import VideoKit

/// Side-by-side player for a video suggestion and the copy being kept.
struct VideoViewer: View {
    let library: any PhotoLibrary
    let model: VideoCleanUpModel
    @Binding var currentID: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    /// Bumped by Space; each pane toggles its own player.
    @State private var playPauseToken = 0

    private var items: [Suggestion] { model.visibleItems }
    private var index: Int? { items.firstIndex { $0.id == currentID } }
    private var current: Suggestion? { index.map { items[$0] } }
    private var hasKeeper: Bool { current.flatMap { model.keeper(for: $0) } != nil }

    var body: some View {
        VStack(spacing: 0) {
            if let s = current {
                HStack(alignment: .top, spacing: 20) {
                    pane(title: model.keeper(for: s) == nil ? "Video" : "This video", asset: s.asset, reason: s.reason)
                    if let keeper = model.keeper(for: s) {
                        pane(title: model.isQueuedForDeletion(keeper.id) ? "Also deleting" : "Keeping",
                             asset: keeper, reason: nil)
                    }
                }
                .padding(20)
            }
            if let notice = model.noticeMessage {
                HStack {
                    Image(systemName: "info.circle")
                    Text(notice)
                    Spacer()
                    Button("OK") { model.clearNotice() }
                }
                .font(.callout)
                .padding(.horizontal, 20).padding(.vertical, 8)
                .background(.yellow.opacity(0.15))
            }
            Divider()
            HStack {
                Button { step(-1) } label: { Image(systemName: "chevron.left") }
                    .disabled((index ?? 0) == 0)
                Button { step(1) } label: { Image(systemName: "chevron.right") }
                    .disabled((index ?? 0) >= items.count - 1)
                if let index { Text("\(index + 1) of \(items.count)").foregroundStyle(.secondary).monospacedDigit() }
                Spacer()
                Button("Delete both (B)") { _ = actOnCurrent(model.deleteBoth) }
                    .disabled(!hasKeeper)
                Button("Swap (S)") { _ = actOnCurrent(model.swapKeeper) }
                    .disabled(!hasKeeper)
                Text("D delete · M maybe · K keep · B delete both · S swap · Space play · Esc close")
                    .font(.caption).foregroundStyle(.secondary)
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .padding(.horizontal, 20).padding(.vertical, 10)
            .background(.bar)
        }
        .frame(minWidth: 760, idealWidth: 1000, minHeight: 520, idealHeight: 700)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { step(-1); return .handled }
        .onKeyPress(.rightArrow) { step(1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
        .onKeyPress(.space) { playPauseToken += 1; return .handled }
        .onKeyPress(characters: ["d", "D"]) { _ in moveCurrent(to: .toDelete) }
        .onKeyPress(characters: ["m", "M"]) { _ in moveCurrent(to: .maybe) }
        .onKeyPress(characters: ["k", "K"]) { _ in moveCurrent(to: .kept) }
        .onKeyPress(characters: ["b", "B"]) { _ in hasKeeper ? actOnCurrent(model.deleteBoth) : .handled }
        .onKeyPress(characters: ["s", "S"]) { _ in hasKeeper ? actOnCurrent(model.swapKeeper) : .handled }
    }

    private func step(_ delta: Int) {
        guard let index, items.indices.contains(index + delta) else { return }
        currentID = items[index + delta].id
    }

    private func moveCurrent(to tab: ResultsTab) -> KeyPress.Result {
        guard let index, tab != model.tab else { return .handled }
        let id = items[index].id
        let next = items.indices.contains(index + 1) ? items[index + 1].id : nil
        var moved = false
        withAnimation(.snappy) { moved = model.move(id, to: tab) }
        guard moved else { return .handled }
        if let next { currentID = next } else { dismiss() }
        return .handled
    }

    /// Runs a delete-both / swap action on the shown video; advances (or closes) only if it succeeded.
    private func actOnCurrent(_ action: (String) -> Bool) -> KeyPress.Result {
        guard let index else { return .handled }
        let id = items[index].id
        let next = items.indices.contains(index + 1) ? items[index + 1].id : nil
        var done = false
        withAnimation(.snappy) { done = action(id) }
        guard done else { return .handled }
        if let next, items.contains(where: { $0.id == next }) { currentID = next }
        else if let first = items.first(where: { $0.id != id }) { currentID = first.id }
        else { dismiss() }
        return .handled
    }

    /// "Length 0:03 · Size 12 MB · Frames checked 6 · Dark 4% · Sharpness 0.0123 · Change 0.21"
    private func scoreLine(_ asset: AssetInfo) -> String {
        let signals = model.signals(for: asset.id)
        let length = asset.duration ?? signals?.duration
        var parts = ["Length \(VideoFormat.duration(length))", "Size \(VideoFormat.size(asset.fileSize))"]
        guard let signals else { return (parts + ["No analysis data"]).joined(separator: " · ") }
        parts.append("Frames checked \(signals.frames.count)")
        if signals.sampled {
            let dark = signals.frames.map(\.quality.darkFraction).reduce(0, +) / Double(signals.frames.count)
            parts.append("Dark \(dark.formatted(.percent.precision(.fractionLength(0))))")
            parts.append("Sharpness \(signals.medianSharpness.formatted(.number.precision(.fractionLength(4))))")
            parts.append("Change \(signals.change.formatted(.number.precision(.fractionLength(2))))")
        } else {
            parts.append("Not checked inside")
        }
        return parts.joined(separator: " · ")
    }

    private func pane(title: String, asset: AssetInfo, reason: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(reason ?? " ").font(.callout).foregroundStyle(.secondary).lineLimit(2)
            VideoPlayerPane(library: library, assetID: asset.id, playPauseToken: playPauseToken, autoplay: reason != nil)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(asset.pixelWidth) × \(asset.pixelHeight) px")
                Text(asset.creationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Date unknown")
                Text(scoreLine(asset)).monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Streams one video with the system player. The player is paused and released when the video changes or the
/// viewer closes.
struct VideoPlayerPane: View {
    let library: any PhotoLibrary
    let assetID: String
    let playPauseToken: Int
    /// Starts playing as soon as the video has loaded.
    var autoplay = false
    @State private var player: AVPlayer?
    @State private var loading = true
    @State private var failed = false

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let player {
                NonFocusablePlayerView(player: player)
                ClickToPlayOverlay(player: player)
            } else if loading {
                ProgressView()
            } else if failed {
                Text("Couldn't load this video from iCloud")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            }
        }
        .task(id: assetID) {
            release()
            loading = true
            failed = false
            do {
                let item = try await library.playerItem(for: assetID)
                guard !Task.isCancelled else { return }
                let newPlayer = AVPlayer(playerItem: item)
                player = newPlayer
                if autoplay { newPlayer.play() }
            } catch {
                guard !Task.isCancelled else { return }
                failed = true
            }
            loading = false
        }
        .onChange(of: playPauseToken) {
            guard let player else { return }
            if player.timeControlStatus == .paused { player.play() } else { player.pause() }
        }
        .onDisappear { release() }
    }

    private func release() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
    }
}

/// An AVPlayerView that never takes keyboard focus, so the viewer's shortcuts keep working after a click on Play.
private final class NonFocusableAVPlayerView: AVPlayerView {
    override var acceptsFirstResponder: Bool { false }
}

private struct NonFocusablePlayerView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = NonFocusableAVPlayerView()
        view.controlsStyle = .inline
        view.player = player
        return view
    }

    func updateNSView(_ view: AVPlayerView, context: Context) {
        if view.player !== player { view.player = player }
    }
}

/// Click anywhere on the picture to play or pause (the bottom strip is left to the player's own controls),
/// with a large play symbol shown while paused.
private struct ClickToPlayOverlay: View {
    let player: AVPlayer
    @State private var playing = false
    private static let controlsHeight: CGFloat = 56

    var body: some View {
        VStack(spacing: 0) {
            Color.clear
                .contentShape(Rectangle())
                .onTapGesture { playing ? player.pause() : player.play() }
                .overlay {
                    if !playing {
                        Image(systemName: "play.circle.fill")
                            .font(.system(size: 64))
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Color.black.opacity(0.45))
                            .shadow(radius: 4)
                            .allowsHitTesting(false)
                    }
                }
            Color.clear.frame(height: Self.controlsHeight).allowsHitTesting(false)
        }
        .onReceive(player.publisher(for: \.timeControlStatus).receive(on: RunLoop.main)) { status in
            playing = status != .paused
        }
        .accessibilityElement()
        .accessibilityLabel(playing ? "Pause video" : "Play video")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction { playing ? player.pause() : player.play() }
    }
}
