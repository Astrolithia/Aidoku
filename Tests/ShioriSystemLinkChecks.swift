import Foundation

@main
struct ShioriSystemLinkChecks {
    static func main() {
        // Backup file types (Finder Open / Drag & Drop)
        for name in ["export.aib", "legacy.aidokumacbackup", "tachi.tmb", "mihon.tachibk", "mihon.proto.gz", "UPPER.AIB"] {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            precondition(ShioriIncomingURL.parse(url) == .backup(url), "expected backup for \(name)")
        }

        // Source packages (.aix)
        let aix = URL(fileURLWithPath: "/tmp/source.aix")
        precondition(ShioriIncomingURL.parse(aix) == .sourcePackage(aix))
        let upperAix = URL(fileURLWithPath: "/tmp/SOURCE.AIX")
        precondition(ShioriIncomingURL.parse(upperAix) == .sourcePackage(upperAix))

        // Local comics and directories
        for name in ["vol1.cbz", "vol2.zip", "novel.epub"] {
            let url = URL(fileURLWithPath: "/tmp/\(name)")
            precondition(ShioriIncomingURL.parse(url) == .localMedia(url), "expected local media for \(name)")
        }
        let folder = URL(fileURLWithPath: "/tmp/comics", isDirectory: true)
        precondition(ShioriIncomingURL.parse(folder) == .localMedia(folder))

        // Unknown file extensions rejected cleanly
        precondition(ShioriIncomingURL.parse(URL(fileURLWithPath: "/tmp/script.sh")) == nil)
        precondition(ShioriIncomingURL.parse(URL(fileURLWithPath: "/tmp/archive.dmg")) == nil)

        // Deep links (shiori://)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://library")!) == .deepLink(.library(local: false)))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://library?scope=local")!) == .deepLink(.library(local: true)))
        precondition(ShioriIncomingURL.parse(URL(string: "SHIORI://HISTORY")!) == .deepLink(.history))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://vocabulary")!) == .deepLink(.vocabulary))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://downloads")!) == .deepLink(.downloads))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://statistics")!) == .deepLink(.statistics))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://settings")!) == .deepLink(.settings))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://opds")!) == .deepLink(.opds))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://komga")!) == .deepLink(.komga))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://kavita")!) == .deepLink(.kavita))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://suwayomi")!) == .deepLink(.suwayomi))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://browse?search=Berserk")!) == .deepLink(.browse(search: "Berserk")))
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://search?q=%E8%BD%BB%E5%B0%8F%E8%AF%B4")!) == .deepLink(.browse(search: "轻小说")))

        // Unsafe / unknown deep links rejected cleanly
        precondition(ShioriIncomingURL.parse(URL(string: "https://example.org/library")!) == nil)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://user:pass@library")!) == nil)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://unknown")!) == nil)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://oauth/mal?code=abc&state=xyz")!) == nil)
        precondition(ShioriIncomingURL.parse(URL(string: "com.astrolithia.shiori://oauth/shikimori?code=abc&state=xyz")!) == nil)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://search?q=%00bad")!) == nil)
        let huge = String(repeating: "a", count: 250)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://search?q=\(huge)")!) == nil)
        precondition(ShioriIncomingURL.parse(URL(string: "shiori://browse?search=\(huge)")!) == .deepLink(.browse(search: nil)))

        print("PASS ShioriSystemLink: Finder backups/.aix/comics, shiori:// deep links, query bounds and credential rejection")
    }
}
