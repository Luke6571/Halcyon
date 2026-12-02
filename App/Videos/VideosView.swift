import SwiftUI
import CleanUpFeature
import LibraryKit
import Recommender
import VideoCleanUpFeature
import VideoKit

struct VideosView: View {
    let library: any PhotoLibrary
    @Bindable var model: VideoCleanUpModel
    @State private var selectedID: String?
    @State private var viewerID: String?
    @FocusState private var gridFocused: Bool
    @State private var gridWidth: CGFloat = 0

    var body: some View {
        Group {
            switch model.state {
            case .needsAccess:
                PhotoAccessView()
            case .idle:
                ContentUnavailableView("Find duplicate and accidental videos", systemImage: "video",
                                       description: Text("Choose a date range, then press Analyse."))
            case .analysing(let progress):
                VideoProgressPanel(progress: progress)
            case .results, .deleting:
                VStack(spacing: 0) {
                    if let notice = model.noticeMessage { noticeBanner(notice) }
                    if model.stoppedFetchingEarly {
                        HStack(spacing: 8) {
                            Image(systemName: "icloud.slash")
                            Text("iCloud copies weren't reachable, so some videos weren't checked inside. Analyse again when online.")
                            Spacer()
                        }
                        .font(.callout)
                        .padding(.horizontal, 20).padding(.vertical, 8)
                        .background(.yellow.opacity(0.15))
                    }
                    if model.largest.isEmpty && model.suggestions.isEmpty { emptyState } else { results }
                }
                .entrance()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Videos")
        .toolbar { if model.state != .needsAccess { toolbarContent } }
        .task { await model.onAppear() }
        .sheet(isPresented: Binding(get: { viewerID != nil }, set: { if !$0 { viewerID = nil } })) {
            VideoViewer(library: library, model: model, currentID: $viewerID)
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
                    Text("Newest first").tag(VideoCleanUpModel.SortOrder.newestFirst)
                    Text("Oldest first").tag(VideoCleanUpModel.SortOrder.oldestFirst)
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
                HStack(alignment: .center, spacing: 16) {
                    if !model.showingLargest {
                        SegmentBar(segments: [
                            .init(value: ResultsTab.toDelete, title: "To Delete", count: model.toDeleteItems.count),
                            .init(value: ResultsTab.maybe, title: "Maybe", count: model.maybeItems.count),
                            .init(value: ResultsTab.kept, title: "Kept", count: model.keptItems.count),
                        ], selection: $model.tab, segmentWidth: 130)
                    }
                    SegmentBar(segments: [
                        .init(value: false, title: "Suggestions", count: nil),
                        .init(value: true, title: "Largest", count: model.largest.count),
                    ], selection: $model.showingLargest, segmentWidth: 118)
                }
                if !model.showingLargest {
                    ScrollView(.horizontal, showsIndicators: false) {
                        SegmentBar(segments: VideoFilter.allCases.map {
                            .init(value: $0, title: $0.title, count: model.count(model.tab, $0))
                        }, selection: $model.filter, segmentWidth: 124)
                    }
                    .scrollBounceBehavior(.basedOnSize)
                    tabActions
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 8)
            if model.showingLargest {
                LargestVideosView(library: library, model: model)
            } else {
                grid
                Divider()
                bottomBar
            }
        }
    }

    private var grid: some View {
        ScrollView {
            if currentItems.isEmpty {
                Text(model.filter != .all ? "Nothing here for this filter"
                     : model.tab == .toDelete ? "Nothing to delete — check Maybe or Largest"
                     : model.tab == .kept ? "No kept videos in these results" : "Nothing here")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding(.top, 60)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: VideoCell.side), spacing: 16, alignment: .top)],
                          alignment: .leading, spacing: 16) {
                    ForEach(currentItems) { s in
                        VideoCell(library: library, suggestion: s, keeper: model.keeper(for: s),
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
        max(1, Int((gridWidth - 40 + 16) / (VideoCell.side + 16)))
    }

    /// Sends the selected video to another tab and selects the video that takes its place.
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
            EmptyView()
        }
    }

    private var header: some View {
        let size = ByteCountFormatter.string(fromByteCount: model.recoverableBytes, countStyle: .file)
        let unchecked = model.notCheckedInside > 0 ? " · \(model.notCheckedInside) not checked inside" : ""
        let shown = model.filter != .all ? " · \(model.count(.toDelete, model.filter)) shown" : ""
        return Text("\(model.toDeleteItems.count) to delete · \(size) recoverable (estimate)\(shown)\(unchecked)")
            .rollingNumbers(model.recoverableBytes)
            .font(.system(.title2, design: .rounded, weight: .semibold))
            .help(model.notCheckedInside > 0
                  ? "These videos weren't available to look inside (for example, still in iCloud), so only their first frame was used."
                  : "")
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
                Text("Delete \(selected) \(selected == 1 ? "video" : "videos")")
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

    private var emptyState: some View {
        ContentUnavailableView {
            Label("No videos found in this range", systemImage: "video.slash")
        } description: {
            Text("Try a wider date range.")
        }
    }
}

private struct VideoProgressPanel: View {
    let progress: VideoProgress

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
        case .poster:
            progress.total == 0 ? "Finding videos…" : "Checking first frames \(progress.processed) of \(progress.total)…"
        case .sampling:
            progress.total == 0 ? "Looking inside videos…" : "Looking inside \(progress.processed) of \(progress.total) videos…"
        case .grouping: "Grouping…"
        }
    }
}
