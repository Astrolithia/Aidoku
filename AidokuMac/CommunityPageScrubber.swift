import SwiftUI

struct CommunityPageScrubber: View {
    let pageIndex: Int
    let pageCount: Int
    let visibleSpread: ClosedRange<Int>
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
        let range = previewIndex.map { $0...$0 } ?? visibleSpread
        let first = range.lowerBound + 1
        let last = range.upperBound + 1
        let label = first == last ? "\(first) / \(pageCount)" : "\(first)–\(last) / \(pageCount)"
        let remaining = max(pageCount - last, 0)
        VStack(spacing: 3) {
            Slider(
                value: sliderValue,
                in: 0...Double(max(1, pageCount - 1)),
                step: 1,
                label: { Text("跳到页码") },
                tick: { _ in nil },
                onEditingChanged: handleEditing
            )
            .labelsHidden()
            .accessibilityValue(Text(label))
            .disabled(pageCount < 2)
            .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)

            ZStack(alignment: .trailing) {
                Text(label)
                    .frame(maxWidth: .infinity)
                    .accessibilityHidden(true)
                if remaining > 0 {
                    Text("还剩 \(remaining) 页")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption.monospacedDigit())
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14))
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
