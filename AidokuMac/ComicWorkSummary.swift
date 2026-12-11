import SwiftUI

/// The compact portrait cover and title column shared by source, local and OPDS detail pages.
struct ComicWorkSummary<Cover: View, Details: View>: View {
    @ViewBuilder let cover: () -> Cover
    @ViewBuilder let details: () -> Details

    var body: some View {
        HStack(alignment: .top, spacing: 16) {
            cover()
                .frame(width: 108, height: 162)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8, content: details)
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

    var body: some View {
        ComicWorkSummary(cover: cover) {
            Text(title)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
                .accessibilityAddTraits(.isHeader)
            HStack(spacing: 10) {
                Label(source, systemImage: sourceIcon)
                if let count {
                    Text("\(count.formatted()) 册")
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(.quaternary, in: Capsule())
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 8)
    }
}
