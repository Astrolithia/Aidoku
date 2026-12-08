import SwiftUI

struct CommunityPageScrubber: View {
    let pageIndex: Int
    let pageCount: Int
    let pageLabel: String
    let isRightToLeft: Bool
    let onSeek: (Int) -> Void

    @State private var previewIndex: Int?

    private var sliderValue: Binding<Double> {
        Binding {
            Double(previewIndex ?? pageIndex)
        } set: { value in
            let target = Int(value.rounded())
            if previewIndex != nil {
                previewIndex = target
            } else {
                // Keyboard and accessibility adjustments don't require a drag.
                onSeek(target)
            }
        }
    }

    var body: some View {
        let label = previewIndex.map { "\($0 + 1) / \(pageCount)" } ?? pageLabel
        VStack(spacing: 2) {
            Slider(
                value: sliderValue,
                in: 0...Double(max(1, pageCount - 1)),
                step: 1,
                onEditingChanged: handleEditing
            ) {
                Text("跳到页码")
            }
            .labelsHidden()
            .accessibilityValue(Text(label))
            .disabled(pageCount < 2)
            .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)

            Text(label)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 5)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 12))
        .contentShape(Rectangle())
    }

    private func handleEditing(_ editing: Bool) {
        if editing {
            previewIndex = pageIndex
        } else if let target = previewIndex {
            previewIndex = nil
            onSeek(target)
        }
    }
}
