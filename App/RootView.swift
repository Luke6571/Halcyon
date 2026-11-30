import SwiftUI
import CleanUpFeature
import LibraryKit

enum SidebarItem: String, CaseIterable, Identifiable {
    case cleanUp = "Clean Up"
    case library = "Library"
    case train = "Train"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .cleanUp: "sparkles"
        case .library: "photo.on.rectangle"
        case .train: "graduationcap"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    let library: any PhotoLibrary
    let cleanUp: CleanUpModel
    @AppStorage("downloadPreviews") private var downloadPreviews = true
    @State private var selection: SidebarItem? = .cleanUp

    var body: some View {
        NavigationSplitView {
            List(SidebarItem.allCases, selection: $selection) { item in
                Label(item.rawValue, systemImage: item.systemImage)
                    .tag(item)
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 200)
        } detail: {
            switch selection ?? .cleanUp {
            case .cleanUp:
                CleanUpView(library: library, model: cleanUp)
            case .library:
                LibraryGridView(library: library)
            case .settings:
                SettingsView(model: cleanUp)
            case .train:
                Text("Coming soon").foregroundStyle(.secondary)
            }
        }
        .onChange(of: downloadPreviews, initial: true) { _, on in cleanUp.allowNetworkPreviews = on }
    }
}
