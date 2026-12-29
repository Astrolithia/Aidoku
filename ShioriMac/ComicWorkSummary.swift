import SwiftUI

/// The compact portrait cover and title column shared by source, local and OPDS detail pages.
struct ComicWorkSummary<Cover: View, Details: View>: View {
    var coverWidth: CGFloat = 120
    @ViewBuilder let cover: () -> Cover
    @ViewBuilder let details: () -> Details

    var body: some View {
        HStack(alignment: .top, spacing: 18) {
            cover()
                .frame(width: coverWidth, height: coverWidth * 1.5)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 9, content: details)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct ComicVolumeDetailsHeader<Cover: View>: View {
    let title: String
    let source: String
    let sourceIcon: String
    var count: Int? = nil
    @ViewBuilder let cover: () -> Cover

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.colorSchemeContrast) private var colorSchemeContrast

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        ComicWorkSummary {
            cover()
                .overlay { ShioriBookSpineCrease() }
                .clipShape(shape)
                .overlay {
                    shape.strokeBorder(ShioriMacPalette.cardBorder(for: colorScheme, contrast: colorSchemeContrast), lineWidth: 0.75)
                }
                .shadow(color: .black.opacity(colorScheme == .dark ? 0.34 : 0.12), radius: 8, y: 4)
        } details: {
            Text(title)
                .font(.title2.weight(.bold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            GlassEffectContainer(spacing: 8) {
                HStack(spacing: 8) {
                    ShioriMacGlassTag(text: source, systemImage: sourceIcon, size: .compact)
                    if let count {
                        ShioriMacGlassTag(text: "\(count.formatted()) 册", size: .compact)
                    }
                }
            }
        }
        .padding(.vertical, 8)
    }
}
