import SwiftUI
import LibraryKit

enum SidebarItem: String, CaseIterable, Identifiable {
    case cleanUp = "Clean Up"
    case train = "Train"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .cleanUp: "sparkles"
        case .train: "graduationcap"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    let library: any PhotoLibrary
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
                LibraryGridView(library: library)
            case .train, .settings:
                Text("Coming soon").foregroundStyle(.secondary)
            }
        }
    }
}
