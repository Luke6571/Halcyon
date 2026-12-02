import SwiftUI
import AnalysisKit
import CleanUpFeature
import LibraryKit
import VideoCleanUpFeature

extension View {
    /// The confirmation shared by every "Reset kept photos…" entry point.
    func resetKeptConfirmation(isPresented: Binding<Bool>, count: Int, onReset: @escaping () -> Void) -> some View {
        confirmationDialog("Reset all kept photos?", isPresented: isPresented) {
            Button("Reset", role: .destructive, action: onReset)
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("\(count) photos will be able to appear in results again. This can't be undone.")
        }
    }
}

struct SettingsView: View {
    let model: CleanUpModel
    let videos: VideoCleanUpModel
    let library: any PhotoLibrary
    @AppStorage("downloadPreviews") private var downloadPreviews = true
    @State private var confirmingReset = false
    @State private var exportProgress: (done: Int, total: Int)?
    @State private var exportMessage: String?
    @AppStorage(ModelSetup.selectionKey) private var chosenModelID = ""
    @State private var models: [ModelEntry] = []

    var body: some View {
        Form {
            Section {
                Toggle("Download previews from iCloud when needed", isOn: $downloadPreviews)
            } footer: {
                Text("Small previews are downloaded through Photos when a photo isn't on this Mac. Nothing else leaves your Mac.")
            }
            Section {
                Picker("Image model", selection: modelSelection) {
                    ForEach(models) { Text($0.displayName).tag($0.id) }
                }
                HStack {
                    Button("Open Models Folder") {
                        try? FileManager.default.createDirectory(at: ModelSetup.modelsFolder,
                                                                 withIntermediateDirectories: true)
                        NSWorkspace.shared.open(ModelSetup.modelsFolder)
                    }
                    Button("Refresh") { models = ModelSetup.catalog() }
                }
                if let problem = ModelSetup.problem {
                    Text(problem).font(.caption).foregroundStyle(.red)
                } else if let active = ModelSetup.activeID, modelSelection.wrappedValue != active {
                    Text("Quit and reopen Halcyon to switch models.").font(.caption).foregroundStyle(.orange)
                }
            } header: {
                Text("Image model")
            } footer: {
                Text("To add a model, put a folder containing a compiled .mlmodelc and a manifest.json in the Models folder. Each model learns from its own Train answers: switching back brings your earlier answers back. \"What's in the photo\" categories (screens, receipts, food…) need the built-in model.")
            }
            Section {
                Button("Reset kept photos…") { confirmingReset = true }
                    .disabled(!model.canResetKept)
            } footer: {
                Text("Photos you chose to keep won't be suggested again until you reset them."
                     + (model.state == .results || model.state == .idle ? "" : " Available when no analysis or deletion is running."))
            }
            Section {
                HStack {
                    Button("Export diagnostics…") { export() }
                        .disabled((model.state != .results && videos.state != .results) || exportProgress != nil)
                    if let p = exportProgress {
                        ProgressView(value: Double(p.done), total: Double(max(p.total, 1)))
                            .frame(maxWidth: 160)
                        Text("\(p.done) of \(p.total)").font(.caption).foregroundStyle(.secondary).monospacedDigit()
                    }
                }
                if let exportMessage {
                    Text(exportMessage).font(.caption).foregroundStyle(.secondary)
                }
            } header: {
                Text("Diagnostics")
            } footer: {
                Text("Saves the last analysis (\(model.analyzedAssets.count) photos, \(videos.largest.count) videos) as spreadsheets of Halcyon's decisions and scores (report.csv, videos.csv), how long each step took (timings.txt), plus small thumbnails, to a folder you choose. Use it to check why photos were or weren't suggested. Nothing is sent anywhere.")
            }
        }
        .formStyle(.grouped)
        .onAppear { models = ModelSetup.catalog() }
        .navigationTitle("Settings")
        .resetKeptConfirmation(isPresented: $confirmingReset, count: model.keptTotalCount) { model.resetKept() }
    }

    /// The saved choice, or the model running now when nothing valid is saved.
    private var modelSelection: Binding<String> {
        Binding(
            get: {
                if models.contains(where: { $0.id == chosenModelID }) { return chosenModelID }
                return ModelSetup.activeID ?? models.first?.id ?? ""
            },
            set: { chosenModelID = $0 })
    }

    private func export() {
        exportMessage = nil
        Task {
            do {
                exportProgress = (0, model.analyzedAssets.count + videos.largest.count)
                let folder = try await DiagnosticsExport.run(model: model, videos: videos, library: library, allowNetwork: downloadPreviews) {
                    exportProgress = ($0, $1)
                }
                exportProgress = nil
                if let folder {
                    exportMessage = "Saved to \(folder.path)"
                    NSWorkspace.shared.activateFileViewerSelecting([folder])
                }
            } catch {
                exportProgress = nil
                exportMessage = "Export failed: \(error.localizedDescription)"
            }
        }
    }
}
