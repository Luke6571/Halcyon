import SwiftUI

/// Explains why Photos access is needed and links to System Settings.
struct PhotoAccessView: View {
    var body: some View {
        ContentUnavailableView {
            Label("Photos Access Needed", systemImage: "photo.on.rectangle.angled")
        } description: {
            Text("Halcyon needs access to your Photos library to find photos you may want to remove. Everything is analysed on this Mac and nothing leaves it.")
        } actions: {
            Button("Open System Settings") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Photos") {
                    NSWorkspace.shared.open(url)
                }
            }
        }
    }
}
