import AidokuRunner
import SwiftUI

struct CommunityMangaDetailsHeader: View {
    let manga: AidokuRunner.Manga
    let sourceName: String

    @State private var showsFullSynopsis = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 16) {
                CommunityMangaCover(cover: manga.cover)
                    .frame(width: 108, height: 162)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 8) {
                    Text(manga.title)
                        .font(.title2.weight(.semibold))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if let authorNames {
                        Text("作者：\(authorNames)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    if let artistNames, artistNames != authorNames {
                        Text("作画：\(artistNames)")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    HStack(spacing: 10) {
                        Label(sourceName, systemImage: "globe")
                        if let publicationStatus {
                            Text(publicationStatus)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 3)
                                .background(.quaternary, in: Capsule())
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }

            if let synopsis {
                VStack(alignment: .leading, spacing: 5) {
                    Text("简介").font(.headline)
                    Text(synopsis)
                        .lineLimit(showsFullSynopsis ? nil : 3)
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)

                    if synopsis.count > 90 || synopsis.contains("\n") {
                        Button(showsFullSynopsis ? "收起简介" : "展开简介") {
                            showsFullSynopsis.toggle()
                        }
                        .buttonStyle(.link)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.vertical, 8)
    }

    private var authorNames: String? { names(manga.authors) }
    private var artistNames: String? { names(manga.artists) }

    private func names(_ values: [String]?) -> String? {
        let result = values?
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "、")
        guard let result, !result.isEmpty else { return nil }
        return result
    }

    private var synopsis: String? {
        guard let value = manga.description?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    private var publicationStatus: String? {
        switch manga.status {
        case .ongoing: "连载中"
        case .completed: "已完结"
        case .cancelled: "已取消"
        case .hiatus: "休刊中"
        case .unknown: nil
        @unknown default: nil
        }
    }
}
