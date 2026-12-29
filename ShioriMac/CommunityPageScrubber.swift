import SwiftUI

struct CommunityPageScrubber: View {
    let pageIndex: Int
    let pageCount: Int
    let visibleSpread: ClosedRange<Int>
    let isRightToLeft: Bool
    let onSeek: (Int) -> Void

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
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
        let progressPercent = pageCount > 0 ? Int((Double(last) / Double(pageCount) * 100).rounded()) : 0
        let shape = RoundedRectangle(cornerRadius: 18, style: .continuous)

        let dock = VStack(spacing: 5) {
            Slider(
                value: sliderValue,
                in: 0...Double(max(1, pageCount - 1)),
                step: 1,
                label: { Text("跳到页码") },
                tick: { _ in nil },
                onEditingChanged: handleEditing
            )
            .labelsHidden()
            .tint(colorScheme == .dark ? Color.white : Color.black)
            .accessibilityValue(Text(label))
            .disabled(pageCount < 2)
            .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)

            HStack(spacing: 10) {
                Text(label)
                    .font(ShioriMacGlass.controlFont(weight: .semibold).monospacedDigit())
                    .foregroundStyle(.primary)
                    .accessibilityHidden(true)

                Spacer(minLength: 8)

                Text(remaining > 0 ? "还剩 \(remaining) 页 · \(progressPercent)%" : "已至本章末页 · 100%")
                    .font(ShioriMacGlass.controlFont(weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .contentShape(shape)

        if reduceTransparency {
            dock
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: shape)
                .overlay {
                    shape.strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.55 : 0.14), radius: 18, y: 8)
        } else {
            dock
                .glassEffect(.regular, in: shape)
                .overlay {
                    if colorSchemeContrast == .increased {
                        shape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased), lineWidth: 1)
                    }
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.45 : 0.12), radius: 18, y: 8)
        }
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
