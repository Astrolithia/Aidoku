import SwiftUI

struct CommunityPageScrubber: View {
    let pageIndex: Int
    let pageCount: Int
    let visibleSpread: ClosedRange<Int>
    let isRightToLeft: Bool
    var onToggleOCR: (() -> Void)? = nil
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
        let isDark = colorScheme == .dark

        let pill = HStack(spacing: 14) {
            Text(label)
                .font(ShioriMacGlass.controlFont(weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .fixedSize()
                .accessibilityHidden(true)

            Slider(
                value: sliderValue,
                in: 0...Double(max(1, pageCount - 1)),
                step: 1,
                label: { Text("跳到页码") },
                tick: { _ in nil },
                onEditingChanged: handleEditing
            )
            .labelsHidden()
            .tint(isDark ? Color.white : Color.black)
            .accessibilityValue(Text(label))
            .disabled(pageCount < 2)
            .environment(\.layoutDirection, isRightToLeft ? .rightToLeft : .leftToRight)

            if let onToggleOCR {
                Button(action: onToggleOCR) {
                    Text("⌘F 查词")
                        .font(ShioriMacGlass.controlFont(weight: .medium))
                        .foregroundStyle(.secondary)
                        .fixedSize()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开或收起右侧页面识别与查词检查器（⌘F）")
            } else if remaining > 0 {
                Text("余 \(remaining) 页")
                    .font(ShioriMacGlass.controlFont(weight: .regular).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
        }
        .padding(.horizontal, 18)
        .frame(height: 44)
        .contentShape(Capsule())

        if reduceTransparency {
            pill
                .background(ShioriMacPalette.cardSurface(for: colorScheme), in: Capsule())
                .overlay {
                    Capsule().strokeBorder(
                        ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast),
                        lineWidth: colorSchemeContrast == .increased ? 1.25 : 0.75
                    )
                }
                .shadow(color: .black.opacity(isDark ? 0.55 : 0.14), radius: 18, y: 8)
        } else {
            pill
                .glassEffect(.regular, in: Capsule())
                .overlay {
                    if colorSchemeContrast == .increased {
                        Capsule().strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: .increased), lineWidth: 1)
                    }
                }
                .shadow(color: .black.opacity(isDark ? 0.45 : 0.12), radius: 18, y: 8)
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
