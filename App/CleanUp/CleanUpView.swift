import SwiftUI
import CleanUpFeature
import LibraryKit

struct CleanUpView: View {
    let library: any PhotoLibrary
    @Bindable var model: CleanUpModel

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
                    if model.groups.isEmpty { emptyState } else { results }
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Clean Up")
        .toolbar { if model.state != .needsAccess { toolbarContent } }
        .task { await model.onAppear() }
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
        ToolbarItemGroup {
            DatePicker("From", selection: startBinding, displayedComponents: .date)
            DatePicker("To", selection: endBinding, displayedComponents: .date)
        }
        ToolbarItem {
            Menu {
                Picker("Sort", selection: $model.sortOrder) {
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

    private var startBinding: Binding<Date> {
        Binding(get: { model.range.start }, set: { model.range = DateRange(start: $0, end: max($0, model.range.end)) })
    }
    private var endBinding: Binding<Date> {
        Binding(get: { model.range.end }, set: { model.range = DateRange(start: min($0, model.range.start), end: $0) })
    }

    // MARK: Results

    private var results: some View {
        VStack(spacing: 0) {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16, pinnedViews: []) {
                    header
                    ForEach(model.groups) { group in
                        GroupSection(library: library, model: model, group: group)
                    }
                }
                .padding(20)
            }
            Divider()
            bottomBar
        }
    }

    private var header: some View {
        let size = ByteCountFormatter.string(fromByteCount: model.recoverableBytes, countStyle: .file)
        let unavailable = model.unavailableCount > 0 ? " · \(model.unavailableCount) unavailable offline" : ""
        return Text("\(model.suggestions.count) suggested · \(size) recoverable (estimate)\(unavailable)")
            .font(.system(.title, design: .rounded, weight: .semibold))
    }

    private var bottomBar: some View {
        HStack {
            Text("\(model.ticked.count) of \(model.suggestions.count) selected")
                .foregroundStyle(.secondary)
            Spacer()
            if model.state == .deleting { ProgressView().controlSize(.small) }
            Button(role: .destructive) { Task { await model.deleteTicked() } } label: {
                Text("Delete \(model.ticked.count) \(model.ticked.count == 1 ? "item" : "items")")
            }
            .buttonStyle(.borderedProminent)
            .tint(.red)
            .disabled(model.ticked.isEmpty || model.state == .deleting)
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

private struct GroupSection: View {
    let library: any PhotoLibrary
    let model: CleanUpModel
    let group: SuggestionGroup

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(alignment: .top, spacing: 12) {
                if let keeper = group.keeper {
                    SuggestionCell(library: library, asset: keeper, role: .keeper)
                }
                ForEach(group.suggestions) { s in
                    SuggestionCell(library: library, asset: s.asset,
                                   role: .member(ticked: model.ticked.contains(s.id)),
                                   reason: s.reason) { model.toggle(s.id) }
                }
            }
            .padding(14)
        }
        .allowsHitTesting(model.state != .deleting)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

private struct ProgressPanel: View {
    let progress: AnalysisProgress

    var body: some View {
        VStack(spacing: 12) {
            if progress.total > 0 {
                ProgressView(value: Double(progress.processed), total: Double(progress.total))
                    .frame(maxWidth: 360)
            } else {
                ProgressView().frame(maxWidth: 360)
            }
            Text(label).foregroundStyle(.secondary).monospacedDigit()
        }
        .padding()
    }

    private var label: String {
        switch progress.phase {
        case .fingerprinting:
            progress.total == 0 ? "Fingerprinting…" : "Fingerprinting \(progress.processed) of \(progress.total)…"
        case .checksumming: "Checking exact duplicates…"
        case .grouping: "Grouping…"
        }
    }
}
