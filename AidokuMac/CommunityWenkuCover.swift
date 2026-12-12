import Foundation

nonisolated enum CommunityWenkuCover {
    /// The extension itself declares this public cover layout for a novel ID. Only use it as a
    /// fallback for this exact source and numeric work key, never from a title or a different edition.
    static func canonical(sourceID: String, mangaKey: String) -> URL? {
        guard sourceID == "zh.wenku8", !mangaKey.isEmpty, mangaKey.utf8.count <= 10,
              mangaKey.utf8.allSatisfy({ (48...57).contains($0) }), let id = UInt32(mangaKey), id > 0 else { return nil }
        return URL(string: "https://img.wenku8.com/image/\(id / 1000)/\(mangaKey)/\(mangaKey)s.jpg")
    }
}
