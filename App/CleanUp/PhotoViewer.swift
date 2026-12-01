import SwiftUI
import CleanUpFeature
import LibraryKit
import Recommender

/// Side-by-side comparison of a suggestion and the copy being kept.
struct PhotoViewer: View {
    let library: any PhotoLibrary
    let model: CleanUpModel
    @Binding var currentID: String?
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool

    private var items: [Suggestion] { model.visibleItems }
    private var index: Int? { items.firstIndex { $0.id == currentID } }
    private var current: Suggestion? { index.map { items[$0] } }
    private var hasKeeper: Bool { current.flatMap { model.keeper(for: $0) } != nil }

    var body: some View {
        VStack(spacing: 0) {
            if let s = current {
                HStack(alignment: .top, spacing: 20) {
                    pane(title: model.keeper(for: s) == nil ? "Photo" : "This photo", id: s.id, asset: s.asset, reason: s.reason)
                    if let keeper = model.keeper(for: s) {
                        pane(title: model.isQueuedForDeletion(keeper.id) ? "Also deleting" : "Keeping",
                             id: keeper.id, asset: keeper, reason: nil)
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
                Text("D delete · M maybe · K keep · B delete both · S swap · Esc close")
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

    /// Runs a delete-both / swap action on the shown photo; advances (or closes) only if it succeeded.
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

    private func learnedSuffix(_ id: String) -> String {
        guard let p = model.learnedScore(for: id) else { return model.learnedScoreAvailable ? " · Learned –" : "" }
        return " · Learned \(p.formatted(.percent.precision(.fractionLength(0)))) remove"
    }

    private func qualityLine(_ id: String) -> String {
        guard let q = model.quality(for: id) else { return "No quality data" }
        let aesthetics = q.aesthetics.map { $0.formatted(.number.precision(.fractionLength(2))) } ?? "–"
        return "Sharpness \(q.sharpness.formatted(.number.precision(.fractionLength(4)))) · Quality \(aesthetics) · "
            + "Brightness \(q.meanLuma.formatted(.percent.precision(.fractionLength(0)))) · "
            + "Faces \(q.faceCount) · Eyes closed \(q.eyesClosedCount)" + learnedSuffix(id)
    }

    private func pane(title: String, id: String, asset: AssetInfo, reason: String?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.headline)
            Text(reason ?? " ").font(.callout).foregroundStyle(.secondary).lineLimit(2)
            ViewerImage(library: library, assetID: id, allowNetwork: model.allowNetworkPreviews)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(asset.pixelWidth) × \(asset.pixelHeight) px")
                Text(asset.fileSize.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "Size unknown")
                Text(asset.creationDate.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? "Date unknown")
                Text(qualityLine(id)).monospacedDigit()
            }
            .font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }
}

private struct ViewerImage: View {
    let library: any PhotoLibrary
    let assetID: String
    let allowNetwork: Bool
    @State private var image: CGImage?
    @State private var loading = true

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 1).resizable().scaledToFit()
                    .overlay(alignment: .bottomTrailing) {
                        if loading { ProgressView().controlSize(.small).padding(10) }
                    }
            } else if loading {
                ProgressView()
            } else {
                Image(systemName: "icloud").font(.largeTitle).foregroundStyle(.secondary)
            }
        }
        .task(id: "\(assetID)-\(allowNetwork)") {
            loading = true
            image = nil
            // Show whatever is on this Mac at once, then swap in a sharp copy (downloaded if needed).
            let quick = (try? await library.thumbnail(for: assetID, maxPixel: 1600, allowNetwork: false)) ?? nil
            guard !Task.isCancelled else { return }
            if let quick { image = quick }
            let sharp = (try? await library.sharpPreview(for: assetID, maxPixel: 1600, allowNetwork: allowNetwork)) ?? nil
            guard !Task.isCancelled else { return }
            if let sharp { image = sharp }
            loading = false
        }
    }
}
