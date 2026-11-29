import SwiftUI
import LibraryKit

/// Thumbnail tile used for both keepers and deletion candidates.
struct SuggestionCell: View {
    enum Role { case keeper, member(ticked: Bool) }

    let library: any PhotoLibrary
    let asset: AssetInfo
    let role: Role
    var reason: String?
    var onToggle: () -> Void = {}

    @State private var image: CGImage?
    static let side: CGFloat = 160

    private var isTicked: Bool {
        if case .member(let t) = role { return t }
        return false
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            thumbnail
                .frame(width: Self.side, height: Self.side)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(alignment: .topLeading) { cornerBadge }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(isTicked ? Color.red.opacity(0.7) : .clear, lineWidth: 2)
                }
            Text(caption)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .frame(width: Self.side, alignment: .leading)
        }
        .contentShape(Rectangle())
        .onTapGesture { if case .member = role { onToggle() } }
        .task(id: asset.id) {
            image = (try? await library.thumbnail(for: asset.id, maxPixel: 320)) ?? nil
        }
        .accessibilityElement(children: .combine)
    }

    private var thumbnail: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(decorative: image, scale: 2).resizable().scaledToFill()
            } else {
                Image(systemName: "icloud").font(.title2).foregroundStyle(.secondary)
            }
        }
        .opacity(role.isUntickedMember ? 0.45 : 1)
    }

    @ViewBuilder private var cornerBadge: some View {
        switch role {
        case .keeper:
            Label("Keeping", systemImage: "checkmark.circle.fill")
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 8).padding(.vertical, 3)
                .background(.green, in: Capsule())
                .foregroundStyle(.white)
                .padding(8)
        case .member(let ticked):
            Image(systemName: ticked ? "checkmark.circle.fill" : "circle")
                .font(.title2)
                .symbolRenderingMode(.palette)
                .foregroundStyle(.white, ticked ? Color.red : Color.black.opacity(0.35))
                .shadow(radius: 2)
                .padding(8)
        }
    }

    private var caption: String {
        switch role {
        case .keeper: ""  // the Keeping badge already says it
        case .member: reason ?? ""
        }
    }
}

private extension SuggestionCell.Role {
    var isUntickedMember: Bool {
        if case .member(let t) = self { return !t }
        return false
    }
}
