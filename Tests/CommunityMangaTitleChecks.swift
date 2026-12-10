@main
struct CommunityMangaTitleChecks {
    static func main() throws {
        let series = "[新约]魔法少女织莉子~Sadness Prayer"
        let original = series + " 【1-24话 22-24是生肉】 【魔法少女おりこ☆マギカ】【已完结】"
        let examples = [
            (original, series),
            ("citrus【1-10卷 全是中文】【citrus 柑橘味香氣】【已完结】", "citrus"),
            ("续作【珍藏版】 【１ ～ ３卷 全是中文】 【完結】", "续作【珍藏版】"),
            ("某漫画【1.5-2.5话 第2.5话是生肉】", "某漫画"),
            ("作品【全是生肉】【連載中】", "作品"),
            ("作品【已完结】【1-2话】【原名】", "作品"),
            ("作品【第1话的生肉大冒险】", "作品【第1话的生肉大冒险】"),
            ("作品【外传】", "作品【外传】"),
            ("作品【1-24话】之后的故事", "作品【1-24话】之后的故事"),
            ("作品【1-24话 未闭合", "作品【1-24话 未闭合"),
            ("【1-24话】", "【1-24话】")
        ]
        for (title, expected) in examples {
            let cleaned = CommunityMangaTitle.cleaned(title, sourceID: "zh.zerobyw")
            try expect(cleaned == expected, "normalize \(title) to \(expected), got \(cleaned)")
            try expect(CommunityMangaTitle.cleaned(cleaned, sourceID: "zh.zerobyw") == cleaned, "repeated loads must be idempotent")
        }
        try expect(CommunityMangaTitle.cleaned(original, sourceID: "zh.copymanga") == original,
                   "never apply Zero's naming convention to other sources")
        print("Community manga title checks passed")
    }

    private static func expect(_ condition: Bool, _ reason: String) throws {
        if !condition { throw Failure(reason: reason) }
    }

    private struct Failure: Error { let reason: String }
}
