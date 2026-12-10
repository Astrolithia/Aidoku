@main
struct CommunityChapterTitleChecks {
    static func main() throws {
        try expect(CommunityChapterTitle.display(name: nil, chapterNumber: nil, volumeNumber: 1) == "第 1 卷",
                   "a volume-only chapter displays the volume instead of an unnamed row")
        try expect(CommunityChapterTitle.display(name: "  特典 ", chapterNumber: nil, volumeNumber: 2) == "第 2 卷 · 特典",
                   "keep an explicit volume title when the source provides one")
        try expect(CommunityChapterTitle.display(name: "日常", chapterNumber: 3, volumeNumber: 1) == "第 3 话 · 日常",
                   "the existing chapter number and title still lead when both numbers exist")
        try expect(CommunityChapterTitle.display(name: "作者訃告", chapterNumber: nil, volumeNumber: nil) == "作者訃告",
                   "keep an unnumbered special title")
        try expect(CommunityChapterTitle.display(name: "  ", chapterNumber: .nan, volumeNumber: 4) == "第 4 卷",
                   "an invalid chapter number and blank name do not hide a valid volume")
        try expect(CommunityChapterTitle.display(name: "\n", chapterNumber: nil, volumeNumber: nil) == "未命名章节",
                   "use the placeholder only when the source provides no usable name or number")
        print("Community chapter title checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
