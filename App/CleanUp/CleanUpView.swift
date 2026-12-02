import SwiftUI
import CleanUpFeature
import LibraryKit
import Recommender

struct CleanUpView: View {
    let library: any PhotoLibrary
    @Bindable var model: CleanUpModel
    @State private var selectedID: String?
    @State private var viewerID: String?
    @State private var confirmingReset = false
    @FocusState private var gridFocused: Bool
    @State private var gridWidth: CGFloat = 0

    var body: some View {
        Group {
            switch model.state {
            case .needsAccess:
                PhotoAccessView()
            case .idle:
                ContentUnavailableView("Find duplicate photos", systemImage: "sparkles",
                                       description: Text("Choose a date range, then press Analyse."))
            case .analysing(let progress):
                ProgressPanel(progress: progress)
            case .results, .deleting:
                VStack(spacing: 0) {
                    if let notice = model.noticeMessage { noticeBanner(notice) }
                    if model.learnedSinceAnalysis { learnedNote }
                    if model.suggestions.isEmpty { emptyState } else { results }
                }
                .entrance()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Clean Up")
        .toolbar { if model.state != .needsAccess { toolbarContent } }
        .task { await model.onAppear() }
        .resetKeptConfirmation(isPresented: $confirmingReset, count: model.keptTotalCount) { model.resetKept() }
        .sheet(isPresented: Binding(get: { viewerID != nil }, set: { if !$0 { viewerID = nil } })) {
            PhotoViewer(library: library, model: model, currentID: $viewerID)
        }
        .alert("Something went wrong", isPresented: errorBinding) {
            Button("OK") { model.clearError() }
        } message: { Text(model.errorMessage ?? "") }
    }

    private var errorBinding: Binding<Bool> {
        Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.clearError() } })
    }

    private var isAnalysing: Bool {
        if case .analysing = model.state { return true }
        return false
    }

    @ToolbarContentBuilder private var toolbarContent: some ToolbarContent {
        ToolbarItem {
            HStack(spacing: 14) {
                dateField("From", selection: startBinding)
                Image(systemName: "arrow.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                dateField("To", selection: endBinding)
            }
            .padding(.horizontal, 10)
        }
        ToolbarItem {
            Menu {
                Picker("Sort", selection: $model.sortOrder) {
                    Text("Most likely to delete").tag(CleanUpModel.SortOrder.mostLikelyToDelete)
                    Text("Newest first").tag(CleanUpModel.SortOrder.newestFirst)
                    Text("Oldest first").tag(CleanUpModel.SortOrder.oldestFirst)
                }.pickerStyle(.inline)
            } label: { Label("Sort", systemImage: "arrow.up.arrow.down") }
        }
        ToolbarItem {
            if isAnalysing {
                Button("Cancel") { model.cancelAnalysis() }
            } else {
                Button("Analyse") { Task { await model.analyse() } }
                    .buttonStyle(.borderedProminent)
                    .disabled(model.state == .deleting)
            }
        }
    }

    private func dateField(_ title: String, selection: Binding<Date>) -> some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.callout)
                .foregroundStyle(.secondary)
            DatePicker(title, selection: selection, displayedComponents: .date)
                .labelsHidden()
                .datePickerStyle(.stepperField)
                .controlSize(.large)
                .frame(minWidth: 120)
        }
    }

    private var startBinding: Binding<Date> {
        Binding(get: { model.range.start }, set: { model.range = DateRange(start: $0, end: max($0, model.range.end)) })
    }
    private var endBinding: Binding<Date> {
        Binding(get: { model.range.end }, set: { model.range = DateRange(start: min($0, model.range.start), end: $0) })
    }

    // MARK: Results

    private var currentItems: [Suggestion] { model.visibleItems }

    private var results: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                header
                SegmentBar(segments: [
                    .init(value: ResultsTab.toDelete, title: "To Delete", count: model.toDeleteItems.count),
                    .init(value: ResultsTab.maybe, title: "Maybe", count: model.maybeItems.count),
                    .init(value: ResultsTab.kept, title: "Kept", count: model.keptItems.count),
                ], selection: $model.tab, segmentWidth: 130)
                ScrollView(.horizontal, showsIndicators: false) {
                    SegmentBar(segments: ResultsFilter.allCases.map {
                        .init(value: $0, title: $0.title, count: model.count(model.tab, $0))
                    }, selection: $model.filter, segmentWidth: 124)
                }
                .scrollBounceBehavior(.basedOnSize)
                tabActions
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
            ScrollView {
                if currentItems.isEmpty {
                    Text(model.filter != .all ? "Nothing here for this filter"
                         : model.tab == .toDelete ? "Nothing to delete — check Maybe"
                         : model.tab == .kept ? "No kept photos in these results" : "Nothing here")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity).padding(.top, 60)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: SuggestionCell.side), spacing: 16, alignment: .top)],
                              alignment: .leading, spacing: 16) {
                        ForEach(currentItems) { s in
                            SuggestionCell(library: library, suggestion: s, keeper: model.keeper(for: s),
                                           ticked: model.ticked.contains(s.id), kept: model.tab == .kept,
                                           selected: selectedID == s.id,
                                           onSelect: { selectedID = s.id; gridFocused = true },
                                           onOpen: { selectedID = s.id; gridFocused = true; viewerID = s.id }) {
                                withAnimation(.snappy) {
                                    if model.tab == .kept { model.unkeep(s.id) } else { model.toggle(s.id) }
                                }
                            }
                            .transition(.scale.combined(with: .opacity))
                        }
                    }
                    .padding(20)
                    .allowsHitTesting(model.state != .deleting)
                }
            }
            .focusable()
            .focused($gridFocused)
            .focusEffectDisabled()
            .onAppear { gridFocused = true }
            .onKeyPress(.leftArrow) { moveSelection(-1) }
            .onKeyPress(.rightArrow) { moveSelection(1) }
            .onKeyPress(.upArrow) { moveSelection(-columns) }
            .onKeyPress(.downArrow) { moveSelection(columns) }
            .followSelection(selectedID)
            .onKeyPress(characters: ["d", "D"]) { _ in moveSelected(to: .toDelete) }
            .onKeyPress(characters: ["m", "M"]) { _ in moveSelected(to: .maybe) }
            .onKeyPress(characters: ["k", "K"]) { _ in moveSelected(to: .kept) }
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { gridWidth = $0 }
            .onChange(of: currentItems.map(\.id), initial: true) { _, ids in
                if let selectedID, ids.contains(selectedID) { return }
                selectedID = ids.first
            }
            .onKeyPress(.space) {
                guard let selectedID, currentItems.contains(where: { $0.id == selectedID }) else { return .ignored }
                viewerID = selectedID
                return .handled
            }
            Divider()
            bottomBar
        }
    }

    private func moveSelection(_ delta: Int) -> KeyPress.Result {
        let items = currentItems
        guard !items.isEmpty else { return .ignored }
        guard let i = items.firstIndex(where: { $0.id == selectedID }) else {
            selectedID = items.first?.id
            return .handled
        }
        let target = min(max(i + delta, 0), items.count - 1)
        guard target != i else { return .ignored }
        selectedID = items[target].id
        return .handled
    }

    /// Columns in the adaptive grid: 20 pt padding each side, 16 pt spacing.
    private var columns: Int {
        max(1, Int((gridWidth - 40 + 16) / (SuggestionCell.side + 16)))
    }

    /// Sends the selected photo to another tab and selects the photo that takes its place.
    private func moveSelected(to tab: ResultsTab) -> KeyPress.Result {
        guard model.state == .results, tab != model.tab, let id = selectedID else { return .ignored }
        let items = currentItems
        guard let i = items.firstIndex(where: { $0.id == id }) else { return .ignored }
        let next = items.indices.contains(i + 1) ? items[i + 1].id : (i > 0 ? items[i - 1].id : nil)
        var moved = false
        withAnimation(.snappy) { moved = model.move(id, to: tab) }
        guard moved else { return .ignored }
        selectedID = next
        return .handled
    }

    @ViewBuilder private var tabActions: some View {
        switch model.tab {
        case .toDelete, .maybe:
            Button("Keep all") { withAnimation(.snappy) { model.keepAll(model.tab) } }
                .disabled(currentItems.isEmpty || model.state == .deleting)
        case .kept:
            Button("Reset kept photos…") { confirmingReset = true }
                .disabled(!model.canResetKept)
        }
    }

    private var header: some View {
        let size = ByteCountFormatter.string(fromByteCount: model.recoverableBytes, countStyle: .file)
        let unavailable = model.unavailableCount > 0 ? " · \(model.unavailableCount) unavailable offline" : ""
        let shown = model.filter != .all ? " · \(model.count(.toDelete, model.filter)) shown" : ""
        return Text("\(model.toDeleteItems.count) to delete · \(size) recoverable (estimate)\(shown)\(unavailable)")
            .font(.system(.title2, design: .rounded, weight: .semibold))
            .rollingNumbers(model.recoverableBytes)
    }

    private var bottomBar: some View {
        // Delete acts on ticked items matching the filter, so the counts follow the filter too.
        let selected = model.count(.toDelete, model.filter)
        let total = selected + model.count(.maybe, model.filter) + model.count(.kept, model.filter)
        return HStack {
            Text("\(selected) of \(total) selected")
                .foregroundStyle(.secondary)
                .rollingNumbers(selected)
            Spacer()
            Text("←→↑↓ select · D delete · M maybe · K keep · Space open · ⌘Z undo")
                .font(.caption)
                .foregroundStyle(.tertiary)
            Spacer()
            if model.state == .deleting { ProgressView().controlSize(.small) }
            Button(role: .destructive) { Task { await model.deleteTicked() } } label: {
                Text("Delete \(selected) \(selected == 1 ? "item" : "items")")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(selected == 0 || model.state == .deleting)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        .background(.bar)
    }

    private func noticeBanner(_ text: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "info.circle")
            Text(text)
            Spacer()
            Button("Dismiss") { model.clearNotice() }.buttonStyle(.borderless)
        }
        .font(.callout)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(.yellow.opacity(0.15))
    }

    private var learnedNote: some View {
        HStack(spacing: 8) {
            Image(systemName: "brain.head.profile")
            Text("Halcyon learned from your answers — Analyse again to use it")
            Spacer()
        }
        .font(.callout)
        .padding(.horizontal, 20).padding(.vertical, 8)
        .background(.tint.opacity(0.12))
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No duplicates found in this range", systemImage: "checkmark.seal")
        } description: {
            VStack(spacing: 4) {
                Text("\(model.analyzedCount) photos analysed.")
                if model.unavailableCount > 0 {
                    Text("\(model.unavailableCount) items unavailable offline")
                }
            }
        }
    }
}

private struct ProgressPanel: View {
    let progress: AnalysisProgress

    var body: some View {
        VStack(spacing: 12) {
            if progress.total > 0 {
                ProgressView(value: Double(progress.processed), total: Double(progress.total))
                    .frame(maxWidth: 360)
                    .motion(progress.processed)
            } else {
                ProgressView().frame(maxWidth: 360)
            }
            Text(label).foregroundStyle(.secondary).monospacedDigit()
                .contentTransition(.opacity)
                .motion(progress.phase)
        }
        .padding()
    }

    private var label: String {
        switch progress.phase {
        case .readingLibrary: "Reading library…"
        case .fingerprinting:
            progress.total == 0 ? "Fingerprinting…" : "Fingerprinting \(progress.processed) of \(progress.total)…"
        case .checksumming: "Checking exact duplicates…"
        case .grouping: "Grouping…"
        }
    }
}
