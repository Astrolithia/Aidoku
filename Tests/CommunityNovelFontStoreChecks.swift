import AppKit
import CoreText
import Foundation
import UniformTypeIdentifiers

@main
struct CommunityNovelFontStoreChecks {
    static func main() async throws {
        let fm = FileManager.default
        let tempRoot = fm.temporaryDirectory.appendingPathComponent("CommunityNovelFontStoreChecks-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: tempRoot, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: tempRoot) }

        try expect(
            UTType.communityNovelFontTypes.contains(where: { $0.preferredFilenameExtension == "otf" }),
            "UTType list should explicitly allow .otf font files"
        )

        let sampleOTF = try locateSystemOTF()
        let storeDir = tempRoot.appendingPathComponent("Fonts", isDirectory: true)

        // 1. Import a real .otf file and verify inspection + registration + resolution.
        let store = CommunityNovelFontStore(directory: storeDir)
        let imported = try await store.importFont(from: sampleOTF)
        try expect(imported.fileName.hasSuffix(".otf"), "stored font preserves .otf extension")
        try expect(imported.originalFileName == sampleOTF.lastPathComponent, "preserves original filename")
        try expect(!imported.postScriptName.isEmpty, "extracts PostScript name from .otf")
        try expect(!imported.displayName.isEmpty, "extracts display name from .otf")
        try expect(fm.fileExists(atPath: store.fontURL(for: imported).path), "copies .otf file into managed Fonts directory")

        let resolved = store.resolveFont(customFontID: imported.id, fontName: imported.postScriptName, size: 21)
        try expect(resolved.fontName == imported.postScriptName, "resolved font uses the loaded .otf PostScript name")
        try expect(abs(resolved.pointSize - 21) < 0.01, "resolved font matches requested point size")
        try expect(
            store.displayName(customFontID: imported.id, fontName: imported.postScriptName) == imported.displayName,
            "displayName resolves to the imported font display name"
        )

        // 2. Re-importing the same .otf file deduplicates by SHA-256.
        let duplicate = try await store.importFont(from: sampleOTF)
        try expect(duplicate.id == imported.id && store.fonts.count == 1, "re-importing identical .otf deduplicates")

        // 3. Reloading store from disk keeps the font registered and resolvable across launches.
        let reloadedStore = CommunityNovelFontStore(directory: storeDir)
        try expect(reloadedStore.fonts.count == 1 && reloadedStore.fonts.first?.id == imported.id, "manifest persists across relaunches")
        let reloadedFont = reloadedStore.resolveFont(customFontID: imported.id, fontName: imported.postScriptName, size: 19)
        try expect(reloadedFont.fontName == imported.postScriptName, "reloaded store still resolves the .otf font")

        // 4. Reject unsupported file extensions.
        let txtFile = tempRoot.appendingPathComponent("not-a-font.txt")
        try Data("hello".utf8).write(to: txtFile)
        do {
            _ = try await reloadedStore.importFont(from: txtFile)
            throw CheckFailure("expected unsupportedFormat for .txt file")
        } catch let error as CommunityNovelFontStore.Failure {
            try expect(error == .unsupportedFormat("txt"), "rejects .txt with unsupportedFormat")
        }

        // 5. Reject corrupt .otf files and leave no stray temporary files.
        let corruptOTF = tempRoot.appendingPathComponent("corrupt.otf")
        try Data("not really opentype data".utf8).write(to: corruptOTF)
        do {
            _ = try await reloadedStore.importFont(from: corruptOTF)
            throw CheckFailure("expected invalidFontFile for corrupt .otf")
        } catch let error as CommunityNovelFontStore.Failure {
            try expect(error == .invalidFontFile, "rejects corrupt .otf with invalidFontFile")
        }

        // 6. Reject empty .otf files.
        let emptyOTF = tempRoot.appendingPathComponent("empty.otf")
        try Data().write(to: emptyOTF)
        do {
            _ = try await reloadedStore.importFont(from: emptyOTF)
            throw CheckFailure("expected invalidFontFile for empty .otf")
        } catch let error as CommunityNovelFontStore.Failure {
            try expect(error == .invalidFontFile, "rejects empty .otf with invalidFontFile")
        }

        let dirItems = try fm.contentsOfDirectory(atPath: storeDir.path)
        try expect(
            !dirItems.contains(where: { $0.hasPrefix(".import-") }),
            "failed imports clean up temporary staging files"
        )

        // 7. Remove the imported font and verify fallback to system font.
        try reloadedStore.removeFont(id: imported.id)
        try expect(reloadedStore.fonts.isEmpty, "removeFont clears record")
        try expect(!fm.fileExists(atPath: reloadedStore.fontURL(for: imported).path), "removeFont deletes stored .otf file")
        try expect(reloadedStore.displayName(customFontID: "", fontName: "") == "系统默认", "empty preference reports system default")

        print("CommunityNovelFontStoreChecks passed (\(imported.originalFileName) -> \(imported.postScriptName))")
    }

    private static func locateSystemOTF() throws -> URL {
        let candidates = [
            "/System/Library/Fonts/Supplemental/STIXGeneral.otf",
            "/System/Library/Fonts/Supplemental/NotoSansJavanese-Regular.otf",
            "/System/Library/Fonts/LastResort.otf"
        ]
        for path in candidates where FileManager.default.fileExists(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        throw CheckFailure("could not find a system .otf font for testing")
    }

    private struct CheckFailure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }

    private static func expect(_ condition: Bool, _ message: String) throws {
        if !condition { throw CheckFailure(message) }
    }
}
