import SwiftUI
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

    var body: some View {
        Form {
            Section {
                Toggle("Download previews from iCloud when needed", isOn: $downloadPreviews)
            } footer: {
                Text("Small previews are downloaded through Photos when a photo isn't on this Mac. Nothing else leaves your Mac.")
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
                Text("Saves the last analysis (\(model.analyzedAssets.count) photos, \(videos.largest.count) videos) as spreadsheets of Halcyon's decisions and scores (report.csv, videos.csv), plus small thumbnails, to a folder you choose. Use it to check why photos were or weren't suggested. Nothing is sent anywhere.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .resetKeptConfirmation(isPresented: $confirmingReset, count: model.keptTotalCount) { model.resetKept() }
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
