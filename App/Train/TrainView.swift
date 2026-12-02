import SwiftUI
import LibraryKit
import TrainFeature

struct TrainView: View {
    let library: any PhotoLibrary
    @Bindable var model: TrainModel
    @State private var reviewing = false
    @State private var offset: CGFloat = 0
    @State private var leaving = false
    @FocusState private var focused: Bool

    private static let swipeThreshold: CGFloat = 120

    var body: some View {
        VStack(spacing: 0) {
            header
            if let notice = model.noticeMessage { noticeBanner(notice) }
            content
            Divider()
            footer
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Train")
        .task {
            if case .card = model.state { return }
            await model.start()
        }
        .onChange(of: model.state) { _, new in
            if case .card = new { focused = true }
        }
        .sheet(isPresented: $reviewing, onDismiss: { focused = true }) { MarkedReviewSheet(library: library, model: model) }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onAppear { focused = true }
        .onKeyPress(.leftArrow) { act(.left) }
        .onKeyPress(.rightArrow) { act(.right) }
        .onKeyPress(characters: ["d", "D"]) { _ in act(isPair ? .removeBoth : .left) }
        .onKeyPress(characters: ["k", "K"]) { _ in act(isPair ? .keepBoth : .right) }
        .onKeyPress(.space) { act(.skip) }
        .background {
            // ⌘Z works while the card has focus.
            Button("Undo") { Task { await model.undo() } }
                .keyboardShortcut("z", modifiers: .command)
                .opacity(0).accessibilityHidden(true)
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            Text(model.statusText)
                .font(.system(.headline, design: .rounded, weight: .semibold))
                .foregroundStyle(.secondary)
                .lineLimit(2)
            Spacer()
            Button { reviewing = true } label: {
                Label(model.markedCount == 0 ? "Nothing marked" : "\(model.markedCount) marked for removal",
                      systemImage: "trash")
                    .font(.callout.weight(.medium))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(model.markedCount == 0 ? Color.primary.opacity(0.06) : Color.red.opacity(0.15),
                                in: Capsule())
                    .foregroundStyle(model.markedCount == 0 ? Color.secondary : Color.red)
            }
            .buttonStyle(.plain)
            .help("View marked photos and release the ones you want to keep (⌘R)")
            .keyboardShortcut("r", modifiers: .command)
            .disabled(model.markedCount == 0 || model.state == .deleting)
            Button(role: .destructive) {
                Task {
                    // Album photos are never deleted in one go; they wait in the review list.
                    let ids = await model.markedItems().filter { !$0.isInUserAlbum }.map(\.id)
                    guard !ids.isEmpty else { reviewing = true; return }
                    await model.deleteMarked(ids)
                }
            } label: { Text("Delete marked…") }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .help("Delete every marked photo that isn't in an album. macOS asks you to confirm first.")
            .disabled(model.markedCount == 0 || model.state == .deleting)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack {
            Image(systemName: "info.circle")
            Text(text)
            Spacer()
            Button("OK") { model.clearNotice() }
        }
        .font(.callout)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(.yellow.opacity(0.15))
    }

    // MARK: Body

    @ViewBuilder private var content: some View {
        switch model.state {
        case .loading:
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        case .modelMissing:
            ContentUnavailableView("Learning model missing", systemImage: "brain.head.profile",
                                   description: Text("Learning model missing — run scripts/fetch-models.sh and rebuild."))
        case .needsAnalysis:
            ContentUnavailableView("Nothing to train on yet", systemImage: "sparkles",
                                   description: Text("Run Analyse in Clean Up first — Train learns from photos Halcyon has analysed."))
        case .deleting:
            VStack(spacing: 12) {
                ProgressView()
                Text("Deleting marked photos…").foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        case .card(let card):
            cardView(card)
                .entrance()
                .padding(24)
                .offset(x: offset)
                .rotationEffect(.degrees(Double(offset) / 40))
                .opacity(1 - min(Double(abs(offset)) / 600, 0.5))
                .gesture(drag(for: card))
                .id(cardID(card))
        }
    }

    @ViewBuilder private func cardView(_ card: TrainCard) -> some View {
        switch card {
        case .single(let a):
            TrainPhoto(library: library, asset: a)
                .overlay(alignment: .top) { swipeHint }
        case .pair(let l, let r):
            HStack(spacing: 20) {
                TrainPhoto(library: library, asset: l, highlighted: offset < -Self.swipeThreshold)
                TrainPhoto(library: library, asset: r, highlighted: offset > Self.swipeThreshold)
            }
        }
    }

    @ViewBuilder private var swipeHint: some View {
        if abs(offset) > 30 {
            Text(offset < 0 ? "Remove" : "Keep")
                .font(.title2.weight(.bold))
                .padding(.horizontal, 16).padding(.vertical, 6)
                .background(offset < 0 ? Color.red : Color.green, in: Capsule())
                .foregroundStyle(.white)
                .padding(16)
        }
    }

    private func cardID(_ card: TrainCard) -> String {
        switch card {
        case .single(let a): a.id
        case .pair(let l, let r): l.id + r.id
        }
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 16) {
            if isPair {
                Button(role: .destructive) { perform(.removeBoth) } label: { Label("Delete both", systemImage: "trash") }
                    .help("Neither is worth keeping: mark both for removal (D)")
                    .disabled(leaving)
            }
            Text(isPair ? "← left is better · → right is better · D delete both · K keep both · Space skip · ⌘Z undo"
                        : "← remove · → keep · Space skip · ⌘Z undo")
                .font(.callout).foregroundStyle(.secondary)
            if isPair {
                Button { perform(.keepBoth) } label: { Label("Keep both", systemImage: "checkmark.circle") }
                    .help("Both are worth keeping (K)")
                    .disabled(leaving)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 10)
        .background(.bar)
    }

    private var isPair: Bool {
        if case .card(.pair) = model.state { return true }
        return false
    }

    // MARK: Actions

    private enum Answer { case left, right, skip, keepBoth, removeBoth }

    private func act(_ a: Answer) -> KeyPress.Result {
        guard case .card = model.state, !leaving else { return .ignored }
        perform(a)
        return .handled
    }

    private func perform(_ a: Answer) {
        guard case .card(let card) = model.state, !leaving else { return }
        leaving = true
        let exit: CGFloat = a == .left ? -900 : (a == .right ? 900 : 0)
        withAnimation(.snappy(duration: 0.22)) { offset = exit }
        Task {
            switch (a, card) {
            case (.skip, _): await model.skip()
            case (.keepBoth, _): await model.keepBoth()
            case (.removeBoth, _): await model.removeBoth()
            case (.left, .single): await model.answerRemove()
            case (.right, .single): await model.answerKeep()
            case (.left, .pair): await model.choose(left: true)
            case (.right, .pair): await model.choose(left: false)
            }
            var t = Transaction(); t.disablesAnimations = true
            withTransaction(t) { offset = 0 }
            leaving = false
        }
    }

    private func drag(for card: TrainCard) -> some Gesture {
        DragGesture(minimumDistance: 8)
            .onChanged { if !leaving { offset = $0.translation.width } }
            .onEnded { value in
                guard !leaving else { return }
                let dx = value.translation.width
                if dx < -Self.swipeThreshold { perform(.left) }
                else if dx > Self.swipeThreshold { perform(.right) }
                else { withAnimation(.snappy) { offset = 0 } }
            }
    }
}
