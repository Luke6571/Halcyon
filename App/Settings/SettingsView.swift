import SwiftUI
import CleanUpFeature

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
    @AppStorage("downloadPreviews") private var downloadPreviews = true
    @State private var confirmingReset = false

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
        }
        .formStyle(.grouped)
        .navigationTitle("Settings")
        .resetKeptConfirmation(isPresented: $confirmingReset, count: model.keptTotalCount) { model.resetKept() }
    }
}
