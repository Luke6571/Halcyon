import SwiftUI
import LibraryKit

@main
struct HalcyonApp: App {
    private let library: any PhotoLibrary = PhotoKitLibrary()

    var body: some Scene {
        WindowGroup {
            RootView(library: library)
        }
    }
}
