import SwiftUI

/// A segmented control whose segments all have the same fixed width, so it never shifts
/// when the counts in its labels change.
struct SegmentBar<Value: Hashable>: View {
    struct Segment: Identifiable {
        let value: Value
        let title: String
        let count: Int?
        var id: Value { value }
    }

    let segments: [Segment]
    @Binding var selection: Value
    var segmentWidth: CGFloat = 118

    @Namespace private var highlight

    var body: some View {
        HStack(spacing: 2) {
            ForEach(segments) { segment in
                let isSelected = segment.value == selection
                Button {
                    withAnimation(.snappy(duration: 0.2)) { selection = segment.value }
                } label: {
                    HStack(spacing: 5) {
                        Text(segment.title)
                            .lineLimit(1)
                        if let count = segment.count {
                            Text("\(count)")
                                .monospacedDigit()
                                .rollingNumbers(count)
                                .foregroundStyle(isSelected ? .primary : .secondary)
                        }
                    }
                    .font(.callout.weight(isSelected ? .semibold : .regular))
                    .frame(width: segmentWidth, height: 24)
                    .contentShape(Rectangle())
                    .background {
                        if isSelected {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .fill(Color(nsColor: .controlBackgroundColor))
                                .shadow(color: .black.opacity(0.15), radius: 1, y: 0.5)
                                .matchedGeometryEffect(id: "selection", in: highlight)
                        }
                    }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
        }
        .padding(2)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(Color.primary.opacity(0.06))
        )
        .fixedSize()
    }
}
