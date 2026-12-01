import SwiftUI
import CleanUpFeature
import LibraryKit
import TrainFeature
import VideoCleanUpFeature

enum SidebarItem: String, CaseIterable, Identifiable {
    case cleanUp = "Clean Up"
    case videos = "Videos"
    case library = "Library"
    case train = "Train"
    case settings = "Settings"

    var id: String { rawValue }

    var systemImage: String {
        switch self {
        case .cleanUp: "sparkles"
        case .videos: "video"
        case .library: "photo.on.rectangle"
        case .train: "graduationcap"
        case .settings: "gearshape"
        }
    }
}

struct RootView: View {
    let library: any PhotoLibrary
    let cleanUp: CleanUpModel
    let videos: VideoCleanUpModel
    let train: TrainModel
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
            case .videos:
                VideosView(library: library, model: videos)
            case .library:
                LibraryGridView(library: library)
            case .settings:
                SettingsView(model: cleanUp, videos: videos, library: library)
            case .train:
                TrainView(library: library, model: train)
            }
        }
        .onChange(of: downloadPreviews, initial: true) { _, on in
            cleanUp.allowNetworkPreviews = on
            videos.allowNetworkPreviews = on
        }
    }
}
