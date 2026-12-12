import Foundation

@main
struct CommunityWenkuCoverChecks {
    static func main() throws {
        try expect(CommunityImageURL.coverAddress("http://img.wenku8.com/image/2/2070/2070s.jpg")?.absoluteString
                   == "https://img.wenku8.com/image/2/2070/2070s.jpg", "upgrade only the reviewed image origin without changing the page path")
        try expect(CommunityImageURL.coverAddress("http://img.wenku8.com:80/image/2/2070/2070s.jpg?v=1")?.absoluteString
                   == "https://img.wenku8.com/image/2/2070/2070s.jpg?v=1", "preserve an existing image query while using HTTPS")
        try expect(CommunityImageURL.coverAddress("http://unrelated.invalid/image.jpg")?.scheme == "http",
                   "do not change an arbitrary source's protocol")
        try expect(CommunityImageURL.coverAddress("http://img.wenku8.com:8080/cover.jpg")?.scheme == "http",
                   "a nonstandard HTTP port is not the reviewed HTTPS service")
        try expect(CommunityWenkuCover.canonical(sourceID: "zh.wenku8", mangaKey: "2070")?.absoluteString
                   == "https://img.wenku8.com/image/2/2070/2070s.jpg", "use the extension's exact source-ID cover rule")
        for key in ["", "0", "-1", "../2070", "2070?a=1", "a title", "4294967296"] {
            try expect(CommunityWenkuCover.canonical(sourceID: "zh.wenku8", mangaKey: key) == nil, "never guess a path from an untrusted ID")
        }
        try expect(CommunityWenkuCover.canonical(sourceID: "other.source", mangaKey: "2070") == nil,
                   "the same ID on another source is not the same work")
        print("Wenku cover URL checks passed")
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw Failure(message: message) }
    }
    private struct Failure: Error { let message: String }
}
